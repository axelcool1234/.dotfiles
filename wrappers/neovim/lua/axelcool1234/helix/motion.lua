local state_module = require("axelcool1234.helix.state")
local position = require("axelcool1234.helix.position")
local range_module = require("axelcool1234.helix.range")
local selection_module = require("axelcool1234.helix.selection")
local word = require("axelcool1234.helix.word")

local M = {}

local function buffer_line(buffer, row)
  return position.line_text(buffer, row)
end

local function cursor_max_column(buffer, row)
  return position.cursor_max_column(buffer, row)
end

local function run_normal_motion(keys, count)
  if keys == "G" then
    local buffer = vim.api.nvim_get_current_buf()
    local last_row = vim.api.nvim_buf_line_count(buffer)
    local target_row = count and count > 0 and math.min(count, last_row) or last_row
    vim.api.nvim_win_set_cursor(0, { target_row, 0 })
    return
  end

  vim.cmd(("normal! %d%s"):format(count or 1, keys))
end

local pos_equal = position.cells_equal

local function normalize_find_char(char)
  if char == "\r" then
    return "\n"
  end

  return char
end

local function grapheme_at_pos(buffer, pos)
  local line = buffer_line(buffer, pos[1])
  local grapheme = position.grapheme_at(line, pos[2])
  if not grapheme and position.is_newline_pos(buffer, pos) then
    return "\n"
  end
  return grapheme
end

local function step_pos(buffer, pos, forward)
  if forward then
    return position.next_pos(buffer, pos)
  end

  return position.prev_pos(buffer, pos)
end

local function stepped_pos(buffer, start_pos, forward, count)
  local pos = { start_pos[1], start_pos[2] }

  for _ = 1, count do
    local next_pos = step_pos(buffer, pos, forward)
    if pos_equal(next_pos, pos) then
      break
    end

    pos = next_pos
  end

  return pos
end

local function find_char_target(buffer, start_pos, char, opts)
  local target_char = normalize_find_char(char)
  local pos = { start_pos[1], start_pos[2] }
  local remaining = opts.count or 1

  while remaining > 0 do
    local found = false

    while true do
      local next_pos = step_pos(buffer, pos, opts.forward)
      if pos_equal(next_pos, pos) then
        return nil
      end

      pos = next_pos
      if grapheme_at_pos(buffer, pos) == target_char then
        if opts.till then
          local till_target = step_pos(buffer, pos, not opts.forward)
          if pos_equal(till_target, start_pos) then
            goto continue_find
          end
        end

        found = true
        break
      end

      ::continue_find::
    end

    if not found then
      return nil
    end

    remaining = remaining - 1
  end

  if opts.till then
    return step_pos(buffer, pos, not opts.forward)
  end

  return pos
end

local function is_backward_word_motion(target)
  return target == "prev_word_start" or target == "prev_long_word_start"
end

local function word_motion_bounds(buffer, target, count, start_pos)
  local backward = is_backward_word_motion(target)
  local next_start = target == "next_word_start" or target == "next_long_word_start"
  local long = target:find("_long_", 1, true) ~= nil
  local step = backward and position.prev_pos or position.next_pos

  local function type_at(pos)
    local category = word.category(grapheme_at_pos(buffer, pos))
    if long and category == "punctuation" then
      return "word"
    end
    return category
  end

  local function next_character(pos)
    local next_pos = step(buffer, pos)
    if not pos_equal(next_pos, pos) then
      return next_pos, type_at(next_pos)
    end
  end

  local function reached_boundary(current_type, next_type)
    if current_type == next_type then
      return false
    end
    if next_type == "newline" then
      return true
    end
    if next_start then
      return next_type ~= "space"
    end
    return current_type ~= "space"
  end

  local current = start_pos
  local current_type = type_at(current)
  local anchor
  for _ = 1, count do
    local next_pos, next_type = next_character(current)
    if not next_type then
      break
    end

    anchor = current
    -- Skip line breaks directly adjacent to the starting cursor.
    while next_type == "newline" do
      current, current_type = next_pos, next_type
      next_pos, next_type = next_character(current)
    end
    if not next_type then
      local edge = next_pos or current
      return edge, edge
    end

    -- A block cursor already at a boundary starts the selection on the next cell.
    if not current_type or current_type == "newline" or reached_boundary(current_type, next_type) then
      anchor = next_pos
    end

    repeat
      current, current_type = next_pos, next_type
      next_pos, next_type = next_character(current)
    until not next_type or reached_boundary(current_type, next_type)
  end

  return anchor, current
end

function M.new(opts)
  local state = opts.state

  local function span_from_cells(anchor, cursor, range_opts)
    return range_module.from_span_cells(vim.api.nvim_get_current_buf(), anchor, cursor, range_opts)
  end

  local function cursor_cell(cell)
    return range_module.cursor_cell(vim.api.nvim_get_current_buf(), cell)
  end

  local function move_visual_with_eof(buffer, source, keys, count, extend, has_preview)
    local last = position.line_count(buffer)
    local cursor = source:cursor()
    local preferred = source.goal_display_col
    if cursor[1] > last then
      if keys == "gj" then
        return cursor, preferred
      end
      local start_col = 1
      if vim.wo.wrap then
        state_module.move_cursor_to_pos({ last, cursor_max_column(buffer, last) })
        vim.cmd("normal! g0")
        start_col = position.display_col(buffer, state_module.current_pos_1indexed())
      end
      local wanted = start_col + (preferred or 1) - 1
      local col = position.grapheme_col_at_display_col(buffer, last, wanted)
      state_module.move_cursor_to_pos({ last, col })
      state_module.set_native_goal_column(wanted)
      if count > 1 then
        run_normal_motion(keys, count - 1)
      end
      return state_module.current_pos_1indexed(), vim.fn.winsaveview().curswant + 1
    end

    if not pos_equal(cursor, state_module.current_pos_1indexed()) then
      state_module.move_cursor_to_pos(cursor)
    end
    -- Projecting a preview cursor into the window resets Neovim's goal.
    if has_preview then
      state_module.set_native_goal_column(preferred or position.display_col(buffer, cursor))
    end
    if keys == "gk" then
      run_normal_motion(keys, count)
      return state_module.current_pos_1indexed(), vim.fn.winsaveview().curswant + 1
    end

    -- Let Neovim traverse any wrapped screen lines before probing the last
    -- step. A blocked step at the bottom can move to Helix's logical EOF.
    if count > 1 then
      run_normal_motion(keys, count - 1)
    end
    local before = state_module.current_pos_1indexed()
    run_normal_motion(keys, 1)
    local after = state_module.current_pos_1indexed()
    local wanted = vim.fn.winsaveview().curswant + 1
    if before[1] ~= last or not pos_equal(before, after) or not position.has_final_newline(buffer) then
      return after, wanted
    end
    if extend then
      return nil
    end

    if vim.wo.wrap then
      vim.cmd("normal! g0")
      wanted = wanted - position.display_col(buffer, state_module.current_pos_1indexed()) + 1
    end
    return { last + 1, 1 }, math.max(wanted, 1)
  end

  local motion = {}

  local function publish_ranges(source_selection, ranges)
    return state.set_preview_selection(selection_module.new(source_selection.buffer, ranges, source_selection.primary_index))
  end

  local function first_nonblank_col(line)
    local byte_col1 = line:find("%S")
    if not byte_col1 then
      return 1
    end

    return position.grapheme_col_from_byte_col0(line, byte_col1 - 1)
  end

  local function direct_motion_target(buffer, pos, keys)
    local row = pos[1]
    local line = buffer_line(buffer, row)

    if keys == "^" then
      return { row, first_nonblank_col(line) }
    end

    if keys == "$" then
      return { row, math.max(position.grapheme_count(line), 1) }
    end

    if keys == "G" then
      local last_row = vim.api.nvim_buf_line_count(buffer)
      local target_row = vim.v.count > 0 and math.min(vim.v.count, last_row) or last_row
      return { target_row, 1 }
    end

    return nil
  end

  local function apply_row_jump(target_row)
    local buffer = vim.api.nvim_get_current_buf()
    local source_selection = state.current_selection()
    local source_entries = source_selection.ranges
    local entries = {}

    for _, source_entry in ipairs(source_entries) do
      local target = { target_row, 1 }

      if state.extend_mode_active() then
        local anchor = source_entry:anchor_cell()
        table.insert(entries, span_from_cells(anchor, target))
      else
        table.insert(entries, cursor_cell(target))
      end
    end

    -- A one-range preview retained after insert remains the source of truth.
    if #source_entries > 1 or state.extend_mode_active() or state.preview_active() then
      publish_ranges(source_selection, entries)
      if not state.extend_mode_active() then
        state.exit_extend_mode()
      end
      return
    end

    state_module.move_cursor_to_pos(entries[1]:cursor())
  end

  local function scroll_view_delta(direction, amount)
    local view = vim.fn.winsaveview()
    local probe = vim.deepcopy(view)
    probe.topline = math.max(1, view.topline + (direction * amount))

    vim.fn.winrestview(probe)
    local adjusted = vim.fn.winsaveview()
    vim.fn.winrestview(view)

    return adjusted.topline - view.topline, view
  end

  local function scroll_cursor(direction, amount)
    local buffer = vim.api.nvim_get_current_buf()
    local source_selection = state.current_selection()
    local source_entries = source_selection.ranges
    local delta, initial_view = scroll_view_delta(direction, amount)
    local last_row = vim.api.nvim_buf_line_count(buffer)
    local entries = {}

    for _, source_entry in ipairs(source_entries) do
      local preferred_col = source_entry.goal_display_col or position.display_col(buffer, source_entry:cursor())
      local target_row = math.max(1, math.min(source_entry:cursor()[1] + (direction * amount), last_row))
      local target_col = position.grapheme_col_at_display_col(buffer, target_row, preferred_col)
      local target = { target_row, target_col }

      if state.extend_mode_active() then
        local anchor = source_entry:anchor_cell()
        table.insert(entries, span_from_cells(anchor, target))
      else
        table.insert(entries, cursor_cell(target))
      end
      entries[#entries].goal_display_col = preferred_col
    end

    local final_view = vim.deepcopy(initial_view)
    final_view.topline = initial_view.topline + delta
    local primary = entries[source_selection.primary_index]
    final_view.lnum = primary:cursor()[1]
    final_view.col = position.byte_col0_from_grapheme_col(position.line_text(buffer, primary:cursor()[1]), primary:cursor()[2])
    if final_view.curswant ~= nil then
      final_view.curswant = math.max(primary.goal_display_col - 1, 0)
    end

    if #source_entries > 1 or state.extend_mode_active() then
      publish_ranges(source_selection, entries)
      vim.fn.winrestview(final_view)
      if not state.extend_mode_active() then
        state.exit_extend_mode()
      end
      return
    end

    if state.preview_active() then
      state.clear_preview()
    end

    state_module.move_cursor_to_pos(entries[1]:cursor())
    vim.fn.winrestview(final_view)
  end

  function motion.scroll_half_page(direction, count_override)
    local amount = count_override or (vim.v.count > 0 and vim.v.count or math.max(math.floor(vim.api.nvim_win_get_height(0) / 2), 1))
    scroll_cursor(direction, amount)
  end

  function motion.scroll_page(direction, count_override)
    local amount = math.max(vim.api.nvim_win_get_height(0) - 2, 1) * (count_override or vim.v.count1)
    scroll_cursor(direction, amount)
  end

  function motion.goto_last_line()
    local last_row = vim.api.nvim_buf_line_count(vim.api.nvim_get_current_buf())
    apply_row_jump(last_row)
  end

  function motion.goto_line()
    local buffer = vim.api.nvim_get_current_buf()
    local last_row = vim.api.nvim_buf_line_count(buffer)
    local target_row = vim.v.count > 0 and math.min(vim.v.count, last_row) or last_row
    apply_row_jump(target_row)
  end

  function motion.apply_word(target, count_override)
    local buffer = vim.api.nvim_get_current_buf()
    local count = count_override or vim.v.count1
    local extend = state.extend_mode_active()
    local backward = is_backward_word_motion(target)
    local selection = state.current_selection():transform(function(source)
      if backward and source.head.row == 1 and source.head.col == 0 then
        return source
      end
      local anchor, cursor = word_motion_bounds(buffer, target, count, source:cursor())
      if not anchor then
        if backward and not extend then
          local start = source:cursor()
          return span_from_cells(start, start):reversed()
        end
        return source
      end
      if backward and not extend and pos_equal(anchor, cursor) then
        return span_from_cells(anchor, cursor):reversed()
      end
      return span_from_cells(extend and source:anchor_cell() or anchor, cursor)
    end)

    state.set_preview_selection(selection)
    if not state.extend_mode_active() then
      state.exit_extend_mode()
    end
  end

  function motion.find_char(kind, char, count_override)
    local buffer = vim.api.nvim_get_current_buf()
    local extend = state.extend_mode_active()
    local matched_any = false
    local opts = {
      count = count_override or vim.v.count1,
      forward = kind == "f" or kind == "t",
      till = kind == "t" or kind == "T",
    }

    local selection = state.current_selection():transform(function(source)
      local cursor = source:cursor()
      local target = find_char_target(buffer, cursor, char, opts)
      if not target then
        return source
      end

      matched_any = true
      return span_from_cells(extend and source:anchor_cell() or cursor, target)
    end)

    if not matched_any then
      return
    end

    state.set_preview_selection(selection)
    if not extend then
      state.exit_extend_mode()
    end
  end

  function motion.normal(keys)
    return function()
      local count = vim.v.count1
      local buffer = vim.api.nvim_get_current_buf()
      local source_selection = state.current_selection()
      local source_entries = source_selection.ranges

      if keys == "gj" or keys == "gk" then
        local extend = state.extend_mode_active()
        local has_preview = state.preview_active()
        local selection = source_selection:transform(function(source)
          local target, preferred = move_visual_with_eof(buffer, source, keys, count, extend, has_preview)
          if not target then
            return source
          end
          local entry = extend and span_from_cells(source:anchor_cell(), target) or cursor_cell(target)
          entry.goal_display_col = preferred
          return entry
        end)
        if extend or has_preview or selection:primary():cursor()[1] > position.line_count(buffer) then
          state.set_preview_selection(selection)
        end
        return
      end

      if keys == "h" or keys == "l" then
        local entries = {}
        local forward = keys == "l"

        for _, source_entry in ipairs(source_entries) do
          local target = stepped_pos(buffer, source_entry:cursor(), forward, count)

          if state.extend_mode_active() then
            local anchor = source_entry:anchor_cell()
            table.insert(entries, span_from_cells(anchor, target))
          else
            table.insert(entries, cursor_cell(target))
          end
        end

        if #source_entries > 1 or state.extend_mode_active() or state.preview_active() then
          publish_ranges(source_selection, entries)
          if not state.extend_mode_active() then
            state.exit_extend_mode()
          end
          return
        end

        state_module.move_cursor_to_pos(entries[1]:cursor())
        return
      end

      if keys == "j" or keys == "k" then
        if #source_entries == 1 and not state.preview_active() and not state.extend_mode_active() then
          run_normal_motion(keys, count)
          return
        end

        local delta = keys == "j" and 1 or -1
        local last_row = vim.api.nvim_buf_line_count(buffer)
        local entries = {}

        for _, source_entry in ipairs(source_entries) do
          local preferred_col = source_entry.goal_display_col or position.display_col(buffer, source_entry:cursor())
          local target_row = math.max(1, math.min(source_entry:cursor()[1] + (delta * count), last_row))
          local target_col = position.grapheme_col_at_display_col(buffer, target_row, preferred_col)
          local target = { target_row, target_col }

          if state.extend_mode_active() then
            local anchor = source_entry:anchor_cell()
            table.insert(entries, span_from_cells(anchor, target))
          else
            table.insert(entries, cursor_cell(target))
          end
          entries[#entries].goal_display_col = preferred_col
        end

        if #source_entries > 1 or state.extend_mode_active() or state.preview_active() then
          publish_ranges(source_selection, entries)
          if not state.extend_mode_active() then
            state.exit_extend_mode()
          end
          return
        end
      end

      local function collect_entries(anchor_from_preview)
        local entries = {}

        for _, source_entry in ipairs(source_entries) do
          state_module.move_cursor_to_pos(source_entry:cursor())
          run_normal_motion(keys, count)
          local pos = state_module.current_pos_1indexed()
          if anchor_from_preview then
            local anchor = source_entry:anchor_cell()
            table.insert(entries, span_from_cells(anchor, pos))
          else
            table.insert(entries, cursor_cell(pos))
          end
        end

        return entries
      end

      if state.extend_mode_active() then
        local direct_entries = {}
        local used_direct_motion = false

        local function append_direct_entry(source_entry)
          local target = direct_motion_target(buffer, source_entry:cursor(), keys)
          if not target then
            return false
          end

          used_direct_motion = true
          local anchor = source_entry:anchor_cell()
          table.insert(direct_entries, span_from_cells(anchor, target))
          return true
        end

        for _, source_entry in ipairs(source_entries) do
          append_direct_entry(source_entry)
        end

        if used_direct_motion then
          publish_ranges(source_selection, direct_entries)
          return
        end

        publish_ranges(source_selection, collect_entries(true))
        return
      end

      if #source_entries > 1 or state.preview_active() then
        publish_ranges(source_selection, collect_entries(false))
        return
      end

      run_normal_motion(keys, count)
    end
  end

  return motion
end

return M
