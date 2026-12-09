local M = {}
local range_module = require("axelcool1234.helix.range")
local transaction_module = require("axelcool1234.helix.transaction")
local surround = require("axelcool1234.helix.surround")
local word_object = require("axelcool1234.helix.word_object")
local indentation = require("axelcool1234.helix.indentation")
local paragraph = require("axelcool1234.helix.paragraph")
local changes = require("axelcool1234.helix.changes")
local treesitter_textobjects = require("axelcool1234.helix.treesitter_textobjects")
local capture_objects = {
  t = "class",
  f = "function",
  a = "parameter",
  c = "comment",
  T = "test",
  e = "entry",
  x = "xml-element",
}

function M.new(opts)
  local state = opts.state
  local state_module = opts.state_module
  local position = opts.position
  local history = opts.history
  local getcharstr = opts.getcharstr
  local repeat_motion = opts.repeat_motion

  local match = {}
  local object_selection_history = {}
  local find_surround_region_at_point
  local find_surround_region_for_selection
  local surround_region_entry_for_source
  local inner_surround_region
  local entry_spans_plain_explicit_pair
  local find_treesitter_seed_node
  local pair_region_from_ts_node

  local function current_buffer()
    return vim.api.nvim_get_current_buf()
  end

  local function span_from_cells(anchor, cursor, range_opts)
    return range_module.from_span_cells(current_buffer(), anchor, cursor, range_opts)
  end

  local function object_history_key(buffer)
    return string.format("%d:%d", vim.api.nvim_get_current_win(), buffer)
  end

  local function line_text(row)
    return position.line_text(current_buffer(), row)
  end

  local function grapheme_at_pos(pos)
    local line = line_text(pos[1])
    if pos[2] < 1 or pos[2] > position.grapheme_count(line) then
      return nil
    end

    return position.grapheme_at(line, pos[2])
  end

  local function current_selection()
    return state.current_selection()
  end

  local function current_preview_selection()
    return state.preview_selection()
  end

  -- Pair helpers

  local surround_pair = surround.for_char
  local surround_pairs = surround.pairs
  local plain_bracket_pairs = surround.plain_pairs

  local function pos_before(left, right)
    return position.compare_cells(left, right) < 0
  end

  local function pos_after(left, right)
    return position.compare_cells(left, right) > 0
  end

  local pos_equal = position.cells_equal

  local function pos_leq(left, right)
    return position.compare_cells(left, right) <= 0
  end

  local function entry_forward(entry)
    return entry:direction() >= 0
  end

  local function same_entry(left, right)
    return pos_equal(left:anchor_cell(), right:anchor_cell()) and pos_equal(left:cursor(), right:cursor())
  end

  local function same_entry_range(entry, start_pos, end_pos)
    return entry and pos_equal(entry:start_cell(), start_pos) and pos_equal(entry:end_cell(), end_pos)
  end

  local function extend_entry_with_target(source_entry, target_entry)
    local start_pos = pos_before(source_entry:start_cell(), target_entry:start_cell()) and source_entry:start_cell() or target_entry:start_cell()
    local end_pos = pos_after(source_entry:end_cell(), target_entry:end_cell()) and source_entry:end_cell() or target_entry:end_cell()
    local target_cursor = entry_forward(target_entry) and target_entry:end_cell() or target_entry:start_cell()

    if pos_before(target_cursor, source_entry:anchor_cell()) then
      return span_from_cells(end_pos, start_pos)
    end

    return span_from_cells(start_pos, end_pos)
  end

  local function region_entry_positions(region)
    return region.start_pos, region.end_pos
  end

  local function region_contains_entry(region, entry)
    local start_pos, end_pos = region_entry_positions(region)
    return not pos_before(entry:start_cell(), start_pos) and not pos_after(entry:end_cell(), end_pos)
  end

  local function entry_is_point(entry)
    return pos_equal(entry:start_cell(), entry:end_cell())
  end

  local function region_contains_entry_with_progress(region, entry)
    local start_pos, end_pos = region_entry_positions(region)
    return not pos_before(entry:start_cell(), start_pos) and not pos_after(entry:end_cell(), end_pos) and (pos_before(start_pos, entry:start_cell()) or pos_after(end_pos, entry:end_cell()))
  end

  local function region_key(region)
    return string.format("%d:%d:%d:%d", region.start_pos[1], region.start_pos[2], region.end_pos[1], region.end_pos[2])
  end

  local function entry_cursor_range(entry)
    return treesitter_textobjects.cursor_range(current_buffer(), entry)
  end

  local function entry_range_for_treesitter(source_entry)
    return source_entry:byte_range()
  end

  local function ts_node_range(node)
    local start_row, start_col, end_row, end_col = node:range()
    return range_module.from_byte_range(current_buffer(), start_row, start_col, end_row, end_col)
  end

  local function ts_node_range_positions(node)
    local range = ts_node_range(node)
    return range:start_cell(), range:end_cell()
  end

  local function host_treesitter_seed_node(source_entry)
    local parser = vim.treesitter.get_parser(current_buffer(), nil, { error = false })
    if not parser then
      return nil
    end

    local start_row, start_col, end_row, end_col = entry_range_for_treesitter(source_entry)
    local range = { start_row, start_col, end_row, end_col }
    parser:parse(range)

    local node = parser:node_for_range(range)
    while node and not node:named() do
      node = node:parent()
    end
    return node
  end

  local function treesitter_node_entry(node, around)
    if not node then
      return nil
    end

    local start_pos, end_pos = ts_node_range_positions(node)
    local region = {
      start_pos = start_pos,
      end_pos = end_pos,
    }

    if not around then
      local pair_region = pair_region_from_ts_node(node, nil)
      local inner = pair_region and inner_surround_region(pair_region) or nil
      if inner then
        region = inner
      end
    end

    local entry = span_from_cells(region.start_pos, region.end_pos)
    return entry
  end

  local function treesitter_node_candidates(source_entry, around)
    local node = host_treesitter_seed_node(source_entry)
    if not node then
      return {}
    end

    local candidates = {}
    local seen = {}
    while node do
      if node:named() then
        local entry = treesitter_node_entry(node, around)
        local key = region_key({ start_pos = entry:start_cell(), end_pos = entry:end_cell() })
        if not seen[key] then
          seen[key] = true
          candidates[#candidates + 1] = {
            node = node,
            entry = entry,
          }
        end
      end
      node = node:parent()
    end

    return candidates
  end

  local function selection_aware_treesitter_entry(source_entry, around)
    local candidates = treesitter_node_candidates(source_entry, around)
    if #candidates == 0 then
      return source_entry
    end

    for index, candidate in ipairs(candidates) do
      if same_entry_range(source_entry, candidate.entry:start_cell(), candidate.entry:end_cell()) then
        local next_candidate = candidates[math.min(index + 1, #candidates)]
        return next_candidate.entry
      end
    end

    return candidates[1].entry
  end

  local function expand_treesitter_entry(source_entry)
    local range = { entry_range_for_treesitter(source_entry) }
    local layer = treesitter_textobjects.language_at(current_buffer(), range)
    local from, to = source_entry:from(), source_entry:to()

    -- Grow through the active injection before climbing into its host.
    while layer do
      local node = layer:node_for_range(range)
      while node do
        local candidate = ts_node_range(node)
        local before = position.compare_boundaries(candidate.anchor, from)
        local after = position.compare_boundaries(candidate.head, to)
        if before <= 0 and after >= 0 and (before < 0 or after > 0) then
          return entry_forward(source_entry) and candidate or candidate:reversed()
        end
        node = node:parent()
      end
      layer = layer:parent()
    end

    return source_entry
  end

  local function coarse_treesitter_entry(source_entry, around)
    local candidates = treesitter_node_candidates(source_entry, around)
    if #candidates == 0 then
      return source_entry
    end

    local best = nil
    for _, candidate in ipairs(candidates) do
      if candidate.node:type() ~= "ERROR" and candidate.node:parent() ~= nil then
        best = candidate.entry
      end
    end

    if best then
      return best
    end

    for _, candidate in ipairs(candidates) do
      if candidate.node:type() ~= "ERROR" then
        best = candidate.entry
      end
    end

    return best or candidates[#candidates].entry
  end

  local function selected_or_seed_treesitter_node(source_entry, include_tokens)
    local range = { entry_range_for_treesitter(source_entry) }
    local layer = treesitter_textobjects.language_at(current_buffer(), range)
    if layer then
      if include_tokens then
        return layer:node_for_range(range)
      end
      return layer:named_node_for_range(range)
    end
  end

  local function edge_named_child(node, edge)
    if node then
      local index = edge == "first" and 0 or node:named_child_count() - 1
      if index >= 0 then
        return node:named_child(index)
      end
    end
  end

  local function treesitter_sibling_entry(source_entry, direction, count, include_tokens)
    local current_node = selected_or_seed_treesitter_node(source_entry, include_tokens)
    if not current_node then
      return source_entry
    end

    local forward = direction == "forward"
    local method = include_tokens and (forward and "next_sibling" or "prev_sibling")
      or (forward and "next_named_sibling" or "prev_named_sibling")
    for _ = 1, count do
      local sibling = nil
      while current_node and not sibling do
        sibling = current_node[method](current_node)
        if not sibling then
          current_node = current_node:parent()
        end
      end
      if not sibling then
        return source_entry
      end
      current_node = sibling
    end

    local entry = treesitter_node_entry(current_node, true) or source_entry
    if include_tokens and not forward then
      return entry:reversed()
    end
    return entry
  end

  local function treesitter_sibling_edge_entry(source_entry, edge)
    local current_node = selected_or_seed_treesitter_node(source_entry)
    if not current_node then
      return source_entry
    end

    local sibling = edge_named_child(current_node:parent(), edge) or current_node
    return treesitter_node_entry(sibling, true) or source_entry
  end

  local function treesitter_child_entry(source_entry, edge, count)
    local current_node = selected_or_seed_treesitter_node(source_entry)
    if not current_node then
      return source_entry
    end

    for _ = 1, count do
      current_node = edge_named_child(current_node, edge)
      if not current_node then
        return source_entry
      end
    end

    return treesitter_node_entry(current_node, true) or source_entry
  end

  local function base_textobject_entry(source_entry, char, around, context)
    if context.words then
      return context.words(source_entry, around)
    end
    if char == "p" then
      local first, last = context.paragraphs:textobject_span(source_entry:cursor()[1], around, vim.v.count1)
      return span_from_cells(first, last)
    end
    local object = capture_objects[char]
    if object then
      return (context.captures and context.captures.containing(source_entry, object, around)) or source_entry
    end

    if char == "z" then
      return selection_aware_treesitter_entry(source_entry, around)
    end

    if char == "Z" then
      return coarse_treesitter_entry(source_entry, around)
    end

    if char == "m" then
      local region = find_surround_region_for_selection(source_entry, nil)
      region = around and region or inner_surround_region(region)
      local entry = surround_region_entry_for_source(region, source_entry)
      return entry or source_entry
    end

    if not char:match("[%w_]") then
      local explicit_pair = surround_pair(char)
      local region = (explicit_pair[1] == explicit_pair[2] or entry_spans_plain_explicit_pair(source_entry, explicit_pair)) and find_surround_region_for_selection(source_entry, char) or find_surround_region_at_point(source_entry:cursor(), char)
      region = around and region or inner_surround_region(region)
      local entry = surround_region_entry_for_source(region, source_entry)
      return entry or source_entry
    end

    return source_entry
  end

  local function repeated_textobject_source_entry(source_entry, char, context)
    local probe_entry = source_entry
    if not entry_is_point(source_entry) then
      local probe_point = entry_forward(source_entry) and position.prev_pos(current_buffer(), source_entry:end_cell()) or position.next_pos(current_buffer(), source_entry:start_cell())
      probe_entry = range_module.cursor_cell(current_buffer(), probe_point)
    end

    local whole_entry = base_textobject_entry(probe_entry, char, true, context)
    if not whole_entry then
      return source_entry
    end

    if not pos_equal(source_entry:start_cell(), whole_entry:start_cell()) or not pos_equal(source_entry:end_cell(), whole_entry:end_cell()) then
      return source_entry
    end

    local target_point = nil
    if entry_forward(source_entry) then
      target_point = position.next_pos(current_buffer(), whole_entry:end_cell())
    else
      target_point = position.prev_pos(current_buffer(), whole_entry:start_cell())
    end

    if not target_point or pos_equal(target_point, source_entry:cursor()) then
      return source_entry
    end

    return range_module.cursor_cell(current_buffer(), target_point)
  end

  local function textobject_entry(source_entry, char, around, context, repeated)
    local repeated_source_entry = source_entry
    if repeated then
      repeated_source_entry = repeated_textobject_source_entry(source_entry, char, context)
    end

    local entry = base_textobject_entry(repeated_source_entry, char, around, context)
    if not same_entry(repeated_source_entry, source_entry) and same_entry(entry, repeated_source_entry) then
      return source_entry
    end

    return entry
  end

  local function select_textobject_char(char, around, indent_count)
    if not char or char == "" then
      return
    end

    local preview = state.preview_selection()
    local select_entry
    local selects_word = char == "w" or char == "W"
    if char == "g" then
      select_entry = changes.textobject(current_buffer())
      if not select_entry then
        return
      end
    elseif char == "i" then
      select_entry = indentation.textobject(current_buffer(), indent_count, around)
    else
      local buffer = current_buffer()
      local context = {
        words = selects_word and word_object.new(buffer, char == "W"),
        paragraphs = char == "p" and paragraph.scan(buffer),
        captures = capture_objects[char] and treesitter_textobjects.new(buffer),
      }
      local repeated = preview and char ~= "m" and char ~= "z" and char ~= "Z" and char:match("[%w_]")
      select_entry = function(entry)
        return textobject_entry(entry, char, around, context, repeated)
      end
    end

    local source = preview or current_selection()
    local extend = state.extend_mode_active()
    local selection = source:transform(function(source_entry)
      local target_entry = select_entry(source_entry)
      if extend then
        if char == "i" or selects_word then
          if source_entry == target_entry then
            return source_entry
          end
          if selects_word and source_entry:direction() < 0 then
            target_entry = target_entry:reversed()
          end
          return source_entry:merge(target_entry)
        end
        return extend_entry_with_target(source_entry, target_entry)
      end
      return target_entry
    end)

    state.set_preview_selection(selection)
  end

  local function select_textobject_preview(around)
    local count = vim.v.count1
    local char = getcharstr()
    if not char then
      return
    end

    repeat_motion.remember(function()
      select_textobject_char(char, around, count)
    end)
    select_textobject_char(char, around, count)
  end

  function match.goto_textobject(object_name, direction, count_override, repetitions)
    local scan = treesitter_textobjects.new(current_buffer())
    local count = count_override or vim.v.count1
    for _ = 1, repetitions or 1 do
      local source = current_selection()
      local moved = false
      local extend = state.extend_mode_active()
      local selection = source:transform(function(entry)
        local target = scan and scan.jump(entry, object_name, direction, count) or entry
        if target == entry then
          return entry
        end
        moved = true
        if not extend then
          return target
        end
        local anchor = entry:anchor_cell()
        local cursor = pos_before(target:end_cell(), anchor) and target:start_cell() or target:end_cell()
        return span_from_cells(anchor, cursor)
      end)

      state.set_preview_selection(selection)
      if not extend then
        state.exit_extend_mode()
      end
      if not moved then
        break
      end
    end
  end

  function match.expand_selection()
    local buffer = current_buffer()
    local source = current_selection()
    local changed = false
    local selection = source:transform(function(source_entry)
      local entry = expand_treesitter_entry(source_entry)
      changed = changed or entry ~= source_entry
      return entry
    end)
    if not changed then
      return
    end

    local history_key = object_history_key(buffer)
    object_selection_history[history_key] = object_selection_history[history_key] or {}
    table.insert(object_selection_history[history_key], source:copy())
    state.set_preview_selection(selection)
  end

  function match.shrink_selection()
    local buffer = current_buffer()
    local current = current_selection()
    local history_key = object_history_key(buffer)
    local stack = object_selection_history[history_key]
    if stack and #stack > 0 then
      local previous = table.remove(stack)
      local contained = true
      for _, previous_entry in ipairs(previous.ranges) do
        local found = false
        for _, current_entry in ipairs(current.ranges) do
          if pos_leq(current_entry:start_cell(), previous_entry:start_cell()) and pos_leq(previous_entry:end_cell(), current_entry:end_cell()) then
            found = true
            break
          end
        end
        if not found then
          contained = false
          break
        end
      end
      if contained then
        state.set_preview_selection(previous)
        return
      end
      object_selection_history[history_key] = {}
    end

    local selection = current:transform(function(source_entry)
      if source_entry:is_cursor() then
        return source_entry
      end
      local node = selected_or_seed_treesitter_node(source_entry, true)
      local child = node and node:child(0) or nil
      local entry = treesitter_node_entry(child, true)
      if not entry
        or not pos_leq(source_entry:start_cell(), entry:start_cell())
        or not pos_leq(entry:end_cell(), source_entry:end_cell())
        or same_entry_range(source_entry, entry:start_cell(), entry:end_cell()) then
        return source_entry
      end
      return entry_forward(source_entry) and entry or entry:reversed()
    end)
    state.set_preview_selection(selection)
  end

  function match.select_sibling(direction)
    state.set_preview_selection(current_selection():transform(function(source_entry)
      return treesitter_sibling_entry(source_entry, direction, 1, true)
    end))
  end

  local function named_children(node)
    local children = {}
    if not node then
      return children
    end
    for index = 0, node:child_count() - 1 do
      local child = node:child(index)
      if child and child:named() then
        children[#children + 1] = child
      end
    end
    return children
  end

  function match.select_all_siblings()
    local source = current_selection()
    local selection = source:transform_iter(function(source_entry, source_index)
      local backward = not entry_forward(source_entry)
      local node = selected_or_seed_treesitter_node(source_entry, true)
      local parent = node and node:parent() or nil
      while parent and parent:child_count() <= 1 do
        parent = parent:parent()
      end
      local siblings = named_children(parent)
      if #siblings == 0 then
        return { source_entry }
      end
      if source_index == source.primary_index and node then
        for sibling_index, sibling in ipairs(siblings) do
          if sibling:id() == node:id() then
            table.remove(siblings, sibling_index)
            table.insert(siblings, 1, sibling)
            break
          end
        end
      end
      local entries = {}
      for _, sibling in ipairs(siblings) do
        local entry = treesitter_node_entry(sibling, true)
        if backward then
          entry = entry:reversed()
        end
        entries[#entries + 1] = entry
      end
      return entries
    end)
    state.set_preview_selection(selection)
  end

  function match.select_all_children()
    local selection = current_selection():transform_iter(function(source_entry)
      local backward = not entry_forward(source_entry)
      local node = selected_or_seed_treesitter_node(source_entry, true)
      local children = named_children(node)
      if #children == 0 then
        return { source_entry }
      end
      local entries = {}
      for _, child in ipairs(children) do
        local entry = treesitter_node_entry(child, true)
        if backward then
          entry = entry:reversed()
        end
        entries[#entries + 1] = entry
      end
      return entries
    end)
    state.set_preview_selection(selection)
  end

  function match.move_parent_node_boundary(edge)
    local buffer = current_buffer()
    local selection = current_selection():transform(function(source_entry)
      local node = selected_or_seed_treesitter_node(source_entry)
      local node_entry = treesitter_node_entry(node, true)
      if not node_entry then
        return source_entry
      else
        local target
        if edge == "end" then
          target = position.next_pos(buffer, node_entry:end_cell())
        else
          target = node_entry:start_cell()
          if pos_equal(source_entry:cursor(), target) then
            local parent = node and node:parent() or nil
            while parent do
              local parent_entry = treesitter_node_entry(parent, true)
              if parent_entry and pos_before(parent_entry:start_cell(), target) then
                target = parent_entry:start_cell()
                break
              end
              parent = parent:parent()
            end
          end
        end
        if state.extend_mode_active() then
          return span_from_cells(source_entry:anchor_cell(), target)
        end
        return range_module.cursor_cell(buffer, target)
      end
    end)
    state.set_preview_selection(selection)
  end

  function match.goto_treesitter_sibling(direction, count_override)
    local source = current_selection()
    local count = count_override or vim.v.count1
    local selection = source:transform(function(source_entry)
      return treesitter_sibling_entry(source_entry, direction, count)
    end)

    state.set_preview_selection(selection)
    if not state.extend_mode_active() then
      state.exit_extend_mode()
    end
  end

  function match.goto_treesitter_sibling_edge(edge)
    local selection = current_selection():transform(function(source_entry)
      return treesitter_sibling_edge_entry(source_entry, edge)
    end)

    state.set_preview_selection(selection)
    if not state.extend_mode_active() then
      state.exit_extend_mode()
    end
  end

  function match.goto_treesitter_child(edge, count_override)
    local source = current_selection()
    local count = count_override or vim.v.count1
    local selection = source:transform(function(source_entry)
      return treesitter_child_entry(source_entry, edge, count)
    end)

    state.set_preview_selection(selection)
    if not state.extend_mode_active() then
      state.exit_extend_mode()
    end
  end

  local function scan_forward(start_pos, visit)
    local last_row = position.line_count(current_buffer())
    for row = start_pos[1], last_row do
      local line = line_text(row)
      local line_len = position.grapheme_count(line)
      local start_col = row == start_pos[1] and start_pos[2] or 1
      if start_col <= line_len then
        for col = start_col, line_len do
          local result = visit(position.grapheme_at(line, col), { row, col })
          if result ~= nil then
            return result
          end
        end
      end
    end

    return nil
  end

  local function scan_backward_before(bound_pos, visit)
    for row = bound_pos[1], 1, -1 do
      local line = line_text(row)
      local line_len = position.grapheme_count(line)
      local start_col = row == bound_pos[1] and math.min(bound_pos[2] - 1, line_len) or line_len
      if start_col >= 1 then
        for col = start_col, 1, -1 do
          local result = visit(position.grapheme_at(line, col), { row, col })
          if result ~= nil then
            return result
          end
        end
      end
    end

    return nil
  end

  local function find_nth_prev_char(char, bound_pos, count)
    local seen = 0
    return scan_backward_before(bound_pos, function(current, pos)
      if current == char then
        seen = seen + 1
        if seen == count then
          return pos
        end
      end
    end)
  end

  local function find_nth_next_char(char, bound_pos, count)
    local seen = 0
    local start_pos = { bound_pos[1], bound_pos[2] + 1 }
    return scan_forward(start_pos, function(current, pos)
      if current == char then
        seen = seen + 1
        if seen == count then
          return pos
        end
      end
    end)
  end

  local function find_nth_open_pair(open, close, bound_pos, count, include_current)
    local current_bound = bound_pos
    local found = nil

    if include_current ~= false and grapheme_at_pos(current_bound) == open then
      if count == 1 then
        return current_bound
      end
      count = count - 1
    end

    for _ = 1, count do
      local step_over = 0
      found = scan_backward_before(current_bound, function(current, pos)
        if current == close then
          step_over = step_over + 1
        elseif current == open then
          if step_over == 0 then
            return pos
          end

          step_over = step_over - 1
        end
      end)

      if not found then
        return nil
      end

      current_bound = found
    end

    return found
  end

  local function find_nth_close_pair(open, close, bound_pos, count, include_current)
    local current_bound = bound_pos
    local found = nil

    if include_current ~= false and grapheme_at_pos(current_bound) == close then
      if count == 1 then
        return current_bound
      end
      count = count - 1
    end

    for _ = 1, count do
      local step_over = 0
      local start_pos = { current_bound[1], current_bound[2] + 1 }
      found = scan_forward(start_pos, function(current, pos)
        if current == open then
          step_over = step_over + 1
        elseif current == close then
          if step_over == 0 then
            return pos
          end

          step_over = step_over - 1
        end
      end)

      if not found then
        return nil
      end

      current_bound = found
    end

    return found
  end

  local function plain_region(open_pos, close_pos)
    if open_pos and close_pos and pos_before(open_pos, close_pos) then
      return { start_pos = open_pos, end_pos = close_pos }
    end
  end

  local function find_plain_explicit_region(ref, pair, count)
    local open, close = pair[1], pair[2]
    local open_pos = find_nth_open_pair(open, close, ref, count)
    local close_pos = find_nth_close_pair(open, close, ref, count)
    return plain_region(open_pos, close_pos)
  end

  local function range_accepts_region(region, entry, allow_exact_current_region)
    if entry_is_point(entry) then
      return region_contains_entry(region, entry)
    end

    if allow_exact_current_region then
      return region_contains_entry(region, entry)
    end

    return region_contains_entry_with_progress(region, entry)
  end

  entry_spans_plain_explicit_pair = function(entry, pair)
    if entry_is_point(entry) then
      return false
    end

    local open, close = pair[1], pair[2]
    if grapheme_at_pos(entry:start_cell()) ~= open or grapheme_at_pos(entry:end_cell()) ~= close then
      return false
    end

    local anchor_char = grapheme_at_pos(entry:anchor_cell())
    local cursor_char = grapheme_at_pos(entry:cursor())
    return (anchor_char == open and cursor_char == close) or (anchor_char == close and cursor_char == open)
  end

  local function plain_maps(candidates)
    local open_to_close = {}
    local close_to_open = {}
    for _, pair in ipairs(candidates) do
      open_to_close[pair[1]] = pair[2]
      close_to_open[pair[2]] = pair[1]
    end

    return open_to_close, close_to_open
  end

  local function seed_forward_open_stacks(start_pos, candidates)
    local open_to_close, close_to_open = plain_maps(candidates)
    local pending_closes = {}
    local unmatched_opens = {}

    for _, pair in ipairs(candidates) do
      pending_closes[pair[2]] = 0
      unmatched_opens[pair[1]] = {}
    end

    scan_backward_before(start_pos, function(current, pos)
      local open = close_to_open[current]
      if open then
        pending_closes[current] = pending_closes[current] + 1
        return nil
      end

      local close = open_to_close[current]
      if not close then
        return nil
      end

      if pending_closes[close] > 0 then
        pending_closes[close] = pending_closes[close] - 1
      else
        table.insert(unmatched_opens[current], { pos[1], pos[2] })
      end

      return nil
    end)

    local open_stacks = {}
    for _, pair in ipairs(candidates) do
      local open = pair[1]
      local seeded = unmatched_opens[open]
      local stack = {}
      for i = #seeded, 1, -1 do
        stack[#stack + 1] = seeded[i]
      end
      open_stacks[open] = stack
    end

    return open_stacks
  end

  local function find_plain_forward_region(entry, candidates, allow_exact_current_region)
    local open_to_close, close_to_open = plain_maps(candidates)

    if entry_is_point(entry) then
      local cursor_char = grapheme_at_pos(entry:cursor())
      if open_to_close[cursor_char] then
        return find_plain_explicit_region(entry:cursor(), { cursor_char, open_to_close[cursor_char] }, 1)
      end
      if close_to_open[cursor_char] then
        return find_plain_explicit_region(entry:cursor(), { close_to_open[cursor_char], cursor_char }, 1)
      end
    end

    local open_stacks = seed_forward_open_stacks(entry:start_cell(), candidates)

    return scan_forward(entry:start_cell(), function(current, close_pos)
      local close = open_to_close[current]
      if close then
        local stack = open_stacks[current]
        stack[#stack + 1] = { close_pos[1], close_pos[2] }
        return nil
      end

      local open = close_to_open[current]
      if not open then
        return nil
      end

      local stack = open_stacks[open]
      if not stack or #stack == 0 then
        return nil
      end

      local open_pos = table.remove(stack)
      local region = plain_region(open_pos, close_pos)
      if region and range_accepts_region(region, entry, allow_exact_current_region) then
        return region
      end

      return nil
    end)
  end

  local function find_plain_closest_region_for_entry(entry, candidates, count, allow_exact_current_region)
    local current_entry = entry
    local current_allow = allow_exact_current_region
    local region = nil

    for _ = 1, count do
      region = find_plain_forward_region(current_entry, candidates, current_allow)
      if not region then
        return nil
      end

      current_entry = span_from_cells(region.start_pos, region.end_pos)
      current_allow = false
    end

    return region
  end

  local function single_char_text(node)
    if not node then
      return nil
    end

    local text = vim.treesitter.get_node_text(node, 0)
    if not text or vim.fn.strchars(text) ~= 1 then
      return nil
    end

    return text
  end

  local function pair_for_char(ch)
    for _, candidate in ipairs(surround_pairs) do
      if candidate[1] == ch or candidate[2] == ch then
        return candidate
      end
    end

    return nil
  end

  local function delimiter_chars(open_node, close_node)
    local opening = vim.treesitter.get_node_text(open_node, 0)
    local closing = vim.treesitter.get_node_text(close_node, 0)
    if not opening or not closing then
      return nil
    end
    local open_type, close_type = open_node:type(), close_node:type()

    -- The Lua grammar uses these token types for all long-bracket levels.
    if open_type == "[[" and close_type == "]]" then
      local equals = opening:match("^%[(=*)%[$")
      if equals and closing == "]" .. equals .. "]" then
        return "[", "]"
      end
    elseif open_type == "string_start" and close_type == "string_end" then
      -- Python includes any literal prefix in the opening syntax token.
      local quotes = opening:match("^[A-Za-z]*(['\"]+)$")
      if quotes and closing == quotes then
        return quotes:sub(1, 1), quotes:sub(1, 1)
      end
    elseif open_type == "${" and close_type == "}" and opening == "${" and closing == "}" then
      return "{", "}"
    elseif open_type == "''" and close_type == "''" and opening == "''" and closing == "''" then
      return "'", "'"
    elseif vim.fn.strchars(opening) == 1 and vim.fn.strchars(closing) == 1 then
      return opening, closing
    end
  end

  local function matches_delimiter_chars(char, open_char, close_char)
    local pair = char and surround_pair(char) or pair_for_char(open_char)
    return pair and pair[1] == open_char and pair[2] == close_char
  end

  local function region_from_delimiter_ranges(opening, closing)
    return {
      start_pos = opening:start_cell(),
      open_end_pos = opening:end_cell(),
      close_start_pos = closing:start_cell(),
      end_pos = closing:end_cell(),
    }
  end

  local function region_from_ts_nodes(open_node, close_node, char)
    local open_char, close_char = delimiter_chars(open_node, close_node)
    if matches_delimiter_chars(char, open_char, close_char) then
      return region_from_delimiter_ranges(ts_node_range(open_node), ts_node_range(close_node))
    end
  end

  local function rust_raw_string_region(node, char)
    -- Rust exposes the content child but folds both delimiters into the
    -- literal node. Recover their spans from the literal's actual boundaries.
    local content = node:named_child(0)
    if not content or content:type() ~= "string_content" or not matches_delimiter_chars(char, '"', '"') then
      return nil
    end

    local start_row, start_col, end_row, end_col = node:range()
    local opening, hashes = line_text(start_row + 1):sub(start_col + 1):match('^([bc]?r(#*)")')
    if not opening then
      return nil
    end

    local closing = '"' .. hashes
    local after_open = start_col + #opening
    local before_close = end_col - #closing
    if before_close < 0 or (start_row == end_row and before_close < after_open)
      or line_text(end_row + 1):sub(before_close + 1, end_col) ~= closing then
      return nil
    end

    local buffer = current_buffer()
    return region_from_delimiter_ranges(
      range_module.from_byte_range(buffer, start_row, start_col, start_row, after_open),
      range_module.from_byte_range(buffer, end_row, before_close, end_row, end_col)
    )
  end

  pair_region_from_ts_node = function(node, char)
    if node and node:type() == "raw_string_literal" then
      return rust_raw_string_region(node, char)
    end
    if not node or node:child_count() < 2 then
      return nil
    end

    return region_from_ts_nodes(node:child(0), node:child(node:child_count() - 1), char)
  end

  local function sibling_pair_region(node, char)
    local node_char = single_char_text(node)
    local pair = node_char and pair_for_char(node_char) or nil
    if not pair or pair[1] == pair[2] then
      return nil
    end

    if char then
      local explicit = surround_pair(char)
      if explicit[1] ~= pair[1] or explicit[2] ~= pair[2] then
        return nil
      end
    end

    local limit = 16
    if node_char == pair[2] then
      local depth = 0
      local sibling = node:prev_sibling()
      while sibling and limit > 0 do
        limit = limit - 1
        local sibling_char = single_char_text(sibling)
        if sibling_char == pair[2] then
          depth = depth + 1
        elseif sibling_char == pair[1] then
          if depth == 0 then
            return region_from_ts_nodes(sibling, node)
          end
          depth = depth - 1
        end
        sibling = sibling:prev_sibling()
      end
    elseif node_char == pair[1] then
      local depth = 0
      local sibling = node:next_sibling()
      while sibling and limit > 0 do
        limit = limit - 1
        local sibling_char = single_char_text(sibling)
        if sibling_char == pair[1] then
          depth = depth + 1
        elseif sibling_char == pair[2] then
          if depth == 0 then
            return region_from_ts_nodes(node, sibling)
          end
          depth = depth - 1
        end
        sibling = sibling:next_sibling()
      end
    end

    return nil
  end

  local function enclosing_sibling_pair_region(node, char, entry, allow_exact)
    -- A subscript has a receiver before its opening bracket. Its index node
    -- can still be bracketed by siblings even though its parent is not.
    local sibling = node:prev_sibling()
    for _ = 1, 16 do
      if not sibling then
        break
      end
      if not sibling:named() then
        local opening = single_char_text(sibling)
        local pair = opening and pair_for_char(opening)
        if pair and opening == pair[1] and pair[1] ~= pair[2] then
          local region = sibling_pair_region(sibling, char)
          if region and range_accepts_region(region, entry, allow_exact) then
            return region
          end
        end
      end
      sibling = sibling:prev_sibling()
    end
  end

  -- Tree-sitter-backed pair discovery

  find_treesitter_seed_node = function(target_entry, tree, language_tree)
    if language_tree then
      local node = language_tree:named_node_for_range(entry_cursor_range(target_entry), { ignore_injections = false })
      if node then
        return node
      end
    end

    if entry_is_point(target_entry) then
      local point_pos = target_entry:cursor()
      local line = line_text(point_pos[1])
      if line == "" then
        return nil
      end

      local col0 = position.byte_col0_from_grapheme_col(line, point_pos[2])
      local end_col0 = position.byte_col0_from_grapheme_col(line, point_pos[2] + 1)
      return tree:root():descendant_for_range(point_pos[1] - 1, col0, point_pos[1] - 1, end_col0)
    end

    local start_row = target_entry:start_cell()[1] - 1
    local start_line = line_text(target_entry:start_cell()[1])
    local start_col = position.byte_col0_from_grapheme_col(start_line, target_entry:start_cell()[2])
    local end_row = target_entry:end_cell()[1] - 1
    local end_line = line_text(target_entry:end_cell()[1])
    local end_col = position.byte_col0_from_grapheme_col(end_line, target_entry:end_cell()[2])
    return tree:root():descendant_for_range(start_row, start_col, end_row, end_col)
  end

  local function find_surround_with_treesitter_for_target(target_entry, char, count, allow_exact_current_region)
    local context = treesitter_textobjects.context_for_entry(current_buffer(), target_entry)
    if not context then
      return nil
    end

    local node = context.language_tree:node_for_range(context.coordinates)
      or find_treesitter_seed_node(target_entry, context.tree, context.language_tree)
    if not node then
      return nil
    end

    local remaining = count
    local seen = {}
    local pair = char and surround_pair(char)
    local same_char = pair and pair[1] == pair[2]
    local use_plain_fallback = true

    while node do
      local region = pair_region_from_ts_node(node, char) or sibling_pair_region(node, char)
        or enclosing_sibling_pair_region(node, char, target_entry, allow_exact_current_region)
      -- Scanning raw text after a counted lookup can pair quotes from
      -- different literals or count bracket characters inside a long token.
      if region and (same_char or not pos_equal(region.start_pos, region.open_end_pos)
        or not pos_equal(region.close_start_pos, region.end_pos))
        and region_contains_entry(region, target_entry) then
        use_plain_fallback = false
      end
      if region and range_accepts_region(region, target_entry, allow_exact_current_region) then
        local key = region_key(region)
        if not seen[key] then
          seen[key] = true
          remaining = remaining - 1
          if remaining == 0 then
            return region
          end
        end
      end

      node = node:parent()
    end

    return nil, use_plain_fallback
  end

  local function resolve_treesitter_surround_region(target_entry, char, count, allow_exact_current_region)
    local ok, region, use_plain_fallback =
      pcall(find_surround_with_treesitter_for_target, target_entry, char, count, allow_exact_current_region)
    if ok then
      return region, use_plain_fallback
    end

    return nil
  end

  local function find_explicit_same_char(char, ref_pos, count, left_bound, right_bound)
    if grapheme_at_pos(ref_pos) == char then
      return nil
    end

    local left_pos = find_nth_prev_char(char, left_bound or ref_pos, count)
    local right_pos = find_nth_next_char(char, right_bound or ref_pos, count)

    return plain_region(left_pos, right_pos)
  end

  local function resolve_plain_surround_region(target_entry, explicit_pair, count, allow_exact_current_region)
    if explicit_pair then
      if entry_is_point(target_entry) then
        return find_plain_explicit_region(target_entry:cursor(), explicit_pair, count)
      end

      if entry_spans_plain_explicit_pair(target_entry, explicit_pair) then
        return find_plain_explicit_region(target_entry:cursor(), explicit_pair, count + 1)
      end
    end

    local plain_candidates = explicit_pair and { explicit_pair } or plain_bracket_pairs
    return find_plain_closest_region_for_entry(target_entry, plain_candidates, count, allow_exact_current_region)
  end

  local function resolve_surround_region_for_target(target_entry, char, opts)
    local allow_exact_current_region = opts and opts.allow_exact_current_region or false
    local count = opts and opts.count or vim.v.count1
    local explicit_pair = char and surround_pair(char) or nil
    local ts_region, use_plain_fallback =
      resolve_treesitter_surround_region(target_entry, char, count, allow_exact_current_region)
    if ts_region or use_plain_fallback == false then
      return ts_region
    end

    if explicit_pair and explicit_pair[1] == explicit_pair[2] then
      return find_explicit_same_char(char, target_entry:cursor(), count)
    end

    return resolve_plain_surround_region(target_entry, explicit_pair, count, allow_exact_current_region)
  end

  find_surround_region_at_point = function(point_pos, char)
    local target_entry = range_module.cursor_cell(current_buffer(), point_pos)
    return resolve_surround_region_for_target(target_entry, char)
  end

  find_surround_region_for_selection = function(entry, char, opts)
    return resolve_surround_region_for_target(entry, char, {
      allow_exact_current_region = opts and opts.allow_exact_current_region or false,
    })
  end

  -- Buffer edit helpers

  local function sort_regions_desc(left, right)
    if left.end_pos[1] == right.end_pos[1] then
      if left.end_pos[2] == right.end_pos[2] then
        if left.start_pos[1] == right.start_pos[1] then
          return left.start_pos[2] > right.start_pos[2]
        end

        return left.start_pos[1] > right.start_pos[1]
      end

      return left.end_pos[2] > right.end_pos[2]
    end

    return left.end_pos[1] > right.end_pos[1]
  end

  local function echo_match_error(message)
    vim.api.nvim_echo({ { message, "ErrorMsg" } }, false, {})
  end

  local function collect_surround_regions(entries, char)
    local regions = {}
    local seen = {}

    for _, entry in ipairs(entries) do
      local first = find_surround_region_at_point(entry:start_cell(), char)
      if not first then
        return nil, "Surround pair not found around all cursors"
      end

      local first_key = region_key(first)
      if seen[first_key] then
        return nil, "Cursors overlap for a single surround pair range"
      end
      seen[first_key] = true
      regions[#regions + 1] = first

      if entry:start_cell()[1] ~= entry:end_cell()[1] then
        local last = find_surround_region_at_point(entry:end_cell(), char)
        if not last then
          return nil, "Surround pair not found around all cursors"
        end

        local last_key = region_key(last)
        if last_key ~= first_key then
          if seen[last_key] then
            return nil, "Cursors overlap for a single surround pair range"
          end
          seen[last_key] = true
          regions[#regions + 1] = last
        end
      end
    end

    table.sort(regions, sort_regions_desc)
    return regions, nil
  end

  local function apply_surround_region_edits(selection, regions, pair)
    local buffer = current_buffer()
    local edit = transaction_module.new(buffer)
    if selection then
      edit:track_selection(selection)
    end
    for _, region in ipairs(regions) do
      local start_pos, end_pos = region_entry_positions(region)
      local start_range = span_from_cells(start_pos, region.open_end_pos or start_pos)
      local end_range = span_from_cells(region.close_start_pos or end_pos, end_pos)
      edit:replace(start_range, pair and pair[1] or "")
      edit:replace(end_range, pair and pair[2] or "")
    end
    return edit:apply().selection
  end

  local function add_surrounds(selection, pair)
    local buffer = current_buffer()
    selection = selection:select_cursor_cells()
    local edit = transaction_module.new(buffer)
    edit:track_selection(selection)
    for _, entry in ipairs(selection.ranges) do
      local range = range_module.copy(buffer, entry)
      edit:insert(range:from(), pair[1])
      edit:insert(range:to(), pair[2])
    end
    return edit:apply().selection
  end

  local function surround_history_selection()
    return current_selection()
  end

  local function normalize_surround_char(char)
    if char == "m" then
      return nil
    end

    return char
  end

  -- Public commands

  function match.surround_add()
    local addition = getcharstr()
    if not addition then
      return
    end

    if addition == "\r" or addition == "\n" then
      local line_ending = vim.bo[current_buffer()].fileformat == "dos" and "\r\n" or "\n"
      addition = line_ending
    end

    local pair = surround_pair(addition)
    local source = surround_history_selection()
    local transaction = history.undo_scope(source)

    if state.preview_active() then
      local selection = add_surrounds(source, pair)

      state.enter_extend_mode()
      state.set_preview_selection(selection, { sync_history = false })
      transaction.commit_now()
      return
    end

    if source:len() > 0 then
      local selection = add_surrounds(source, pair)

      state.enter_extend_mode()
      state.set_preview_selection(selection, { sync_history = false })
      transaction.commit_now()
      return
    end
  end

  function match.surround_delete()
    if state.preview_active() then
      local deletion = getcharstr()
      if not deletion then
        return
      end

      deletion = normalize_surround_char(deletion)

      local selection = current_preview_selection()
      local regions, err = collect_surround_regions(selection.ranges, deletion)
      if not regions then
        echo_match_error(err)
        return
      end

      local transaction = history.undo_scope(selection)
      local updated = apply_surround_region_edits(selection, regions)
      state.set_preview_selection(updated, { sync_history = false })
      transaction.commit_now()
      return
    end

    local char = getcharstr()
    if not char then
      return
    end

    char = normalize_surround_char(char)

    local selection = surround_history_selection()
    local regions, err = collect_surround_regions(selection.ranges, char)
    if not regions then
      echo_match_error(err)
      return
    end

    local transaction = history.undo_scope(selection)
    apply_surround_region_edits(nil, regions)
    transaction.commit_now()
  end

  function match.surround_replace()
    if state.preview_active() then
      local deletion = getcharstr()
      if not deletion then
        return
      end

      deletion = normalize_surround_char(deletion)

      local selection = current_preview_selection()
      local regions, err = collect_surround_regions(selection.ranges, deletion)
      if not regions then
        echo_match_error(err)
        return
      end

      local addition = getcharstr()
      if not addition then
        return
      end

      local transaction = history.undo_scope(selection)
      local updated = apply_surround_region_edits(selection, regions, surround_pair(addition))
      state.set_preview_selection(updated, { sync_history = false })
      transaction.commit_now()
      return
    end

    local deletion = getcharstr()
    if not deletion then
      return
    end

    deletion = normalize_surround_char(deletion)

    local selection = surround_history_selection()
    local regions, err = collect_surround_regions(selection.ranges, deletion)
    if not regions then
      echo_match_error(err)
      return
    end

    local addition = getcharstr()
    if not addition then
      return
    end

    local transaction = history.undo_scope(selection)
    apply_surround_region_edits(nil, regions, surround_pair(addition))
    transaction.commit_now()
  end

  function match.surround_delete_nearest()
    if state.preview_active() then
      local selection = current_preview_selection()
      local regions, err = collect_surround_regions(selection.ranges, nil)
      if not regions then
        echo_match_error(err)
        return
      end

      local transaction = history.undo_scope(selection)
      local updated = apply_surround_region_edits(selection, regions)
      state.set_preview_selection(updated, { sync_history = false })
      transaction.commit_now()
      return
    end

    local selection = surround_history_selection()
    local regions, err = collect_surround_regions(selection.ranges, nil)
    if not regions then
      echo_match_error(err)
      return
    end

    local transaction = history.undo_scope(selection)
    apply_surround_region_edits(nil, regions)
    transaction.commit_now()
  end

  -- Selection transforms

  surround_region_entry_for_source = function(region, source_entry)
    if not region then
      return nil
    end

    local start_pos, end_pos = region_entry_positions(region)
    local entry = span_from_cells(start_pos, end_pos)
    return entry_forward(source_entry) and entry or entry:reversed()
  end

  inner_surround_region = function(region)
    if not region then
      return nil
    end

    local start_pos, end_pos = region_entry_positions(region)

    if pos_equal(start_pos, end_pos) then
      return region
    end

    local first = position.next_pos(current_buffer(), region.open_end_pos or start_pos)
    local last = position.prev_pos(current_buffer(), region.close_start_pos or end_pos)
    if pos_leq(first, last) then
      return { start_pos = first, end_pos = last }
    end
  end

  function match.select_around_pair()
    select_textobject_preview(true)
  end

  function match.select_inside_pair()
    select_textobject_preview(false)
  end

  local function matching_pair_target(ref)
    local region = find_surround_region_at_point(ref, nil)
    if region then
      local start_pos, end_pos = region_entry_positions(region)
      local close_start = region.close_start_pos or end_pos
      if pos_leq(close_start, ref) then
        return start_pos
      end

      return close_start
    end

    return ref
  end

  function match.goto_match()
    repeat_motion.remember(match.goto_match)
    if state.preview_active() and state.extend_mode_active() then
      state.set_preview_selection(current_preview_selection():transform(function(entry)
        return span_from_cells(entry:anchor_cell(), matching_pair_target(entry:cursor()))
      end))
      return
    end

    local selection = current_selection():transform(function(entry)
      local point = matching_pair_target(entry:cursor())
      return range_module.cursor_cell(current_buffer(), point)
    end)

    if state.preview_active() then
      state.clear_preview()
    end
    state.set_preview_selection(selection)
  end

  return match
end

return M
