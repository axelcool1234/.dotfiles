local M = {}
local position = require("axelcool1234.helix.position")
local range_module = require("axelcool1234.helix.range")
local selection_module = require("axelcool1234.helix.selection")
local state_module = require("axelcool1234.helix.state")

local label_alphabet = "asdfjklghqwertyuiopzxcvbnmASDFJKLGHQWERTYUIOPZXCVBNM"
local word_labels = vim.split(label_alphabet, "")
local treesitter_label_alphabet = label_alphabet:gsub("n", ""):gsub("p", "")

local function setup_highlights()
  vim.api.nvim_set_hl(0, "HelixFlashLabel", { link = "Substitute", default = true })
  vim.api.nvim_set_hl(0, "HelixFlashTarget", { link = "Search", default = true })
  vim.api.nvim_set_hl(0, "HelixFlashJumpCurrent", { link = "IncSearch", default = true })
  vim.api.nvim_set_hl(0, "HelixFlashCurrent", { link = "Visual", default = true })
  vim.api.nvim_set_hl(0, "HelixFlashCursor", { link = "Cursor", default = true })
  vim.api.nvim_set_hl(0, "HelixFlashBackdrop", { link = "Comment", default = true })
end

local function same_pos(left, right)
  return left[1] == right[1] and left[2] == right[2]
end

local function same_range(entry, start_pos, end_pos)
  return entry
    and entry:start_cell()
    and entry:end_cell()
    and same_pos(entry:start_cell(), start_pos)
    and same_pos(entry:end_cell(), end_pos)
end

local function pos_id(pos, win)
  return string.format("%d:%d:%d", win or 0, pos[1], pos[2])
end

local function range_id(start_pos, end_pos, win)
  return string.format("%d:%d:%d:%d:%d", win or 0, start_pos[1], start_pos[2], end_pos[1], end_pos[2])
end

local function key_code(char)
  if not char then
    return nil
  end
  return vim.fn.keytrans(char)
end

local function is_printable_char(char)
  return type(char) == "string" and vim.fn.strchars(char) == 1 and vim.fn.strtrans(char) == char
end

local function smart_case_fold(text, pattern)
  if pattern:find("%u") then
    return text
  end
  return text:lower()
end

function M.new(opts)
  local flash = {}
  local state = opts.state
  local getcharstr = assert(opts.getcharstr, "getcharstr helper is required")
  local push_snapshot = assert(opts.push_snapshot, "jumplist push callback is required")
  local namespace = vim.api.nvim_create_namespace("axelcool1234-helix-flash")

  setup_highlights()

  local function clear(buffers)
    for _, buffer in ipairs(buffers) do
      if vim.api.nvim_buf_is_valid(buffer) then
        vim.api.nvim_buf_clear_namespace(buffer, namespace, 0, -1)
      end
    end
    vim.api.nvim_echo({}, false, {})
  end

  local function visible_window_info(win)
    return vim.fn.getwininfo(win)[1]
  end

  local function compile_exact_pattern(pattern)
    if pattern == "" then
      return nil
    end

    local compiled = "\\V" .. pattern:gsub("\\", "\\\\")
    if vim.o.ignorecase then
      if vim.o.smartcase and pattern:find("[A-Z]") then
        compiled = compiled .. "\\C"
      else
        compiled = compiled .. "\\c"
      end
    end
    return compiled
  end

  local function collect_visible_matches(wins, current_win, origin, pattern)
    local compiled = compile_exact_pattern(pattern)
    if not compiled then
      return {}
    end

    local matches = {}

    for index, win in ipairs(wins) do
      local info = visible_window_info(win)
      if info then
        local buffer = vim.api.nvim_win_get_buf(win)
        local first_row = math.max(1, info.topline)
        local max_row = math.min(info.botline, vim.api.nvim_buf_line_count(buffer))
        local width = math.max(vim.api.nvim_win_get_width(win), 1)
        local rank = win == current_win and 0 or index

        if first_row <= max_row then
          local lines = vim.api.nvim_buf_get_lines(buffer, first_row - 1, max_row, false)
          local hits = vim.fn.matchbufline(buffer, compiled, first_row, max_row)
          local row, line, scan
          for hit_index, hit in ipairs(hits) do
            if hit.lnum ~= row then
              row = hit.lnum
              line = lines[row - first_row + 1]
              -- Dense matches on a long row can share a single Unicode scan.
              local eighth_hit = hits[hit_index + 7]
              scan = #line >= 128 and eighth_hit and eighth_hit.lnum == row
                and position.scan_graphemes_by_byte(line) or nil
            end
            local col = scan and scan(hit.byteidx) or position.grapheme_col_from_byte_col0(line, hit.byteidx)
            local target = { row, col }
            local start_byte = hit.byteidx
            local end_byte = start_byte + #hit.text
            local next_char
            if scan then
              local _, grapheme = scan(end_byte)
              next_char = grapheme
            else
              next_char = position.grapheme_at(line, position.grapheme_col_from_byte_col0(line, end_byte))
              -- Highlight complete graphemes when the match ends inside one.
              local last_col = position.grapheme_col_from_byte_col0(line, end_byte - 1)
              start_byte = position.byte_col0_from_grapheme_col(line, col)
              end_byte = position.byte_col0_from_grapheme_col(line, last_col + 1)
            end
            matches[#matches + 1] = {
              win = win,
              buffer = buffer,
              pos = target,
              start_byte = start_byte,
              end_byte = end_byte,
              next_char = next_char,
              jumpable = rank ~= 0 or not same_pos(target, origin),
              distance = math.abs(row - origin[1]) * width + math.abs(col - origin[2]),
              win_rank = rank,
            }
          end
        end
      end
    end

    table.sort(matches, function(left, right)
      if left.win_rank ~= right.win_rank then
        return left.win_rank < right.win_rank
      end
      if left.distance == right.distance then
        if left.pos[1] == right.pos[1] then
          return left.pos[2] < right.pos[2]
        end
        return left.pos[1] < right.pos[1]
      end
      return left.distance < right.distance
    end)

    return matches
  end

  local function next_chars_for_matches(matches, pattern)
    local next_chars = {}
    for _, match in ipairs(matches) do
      local next_char = match.next_char
      if match.jumpable and next_char then
        next_chars[smart_case_fold(next_char, pattern)] = true
      end
    end
    return next_chars
  end

  local function assign_labels(matches, pattern, used_labels)
    local disallowed = next_chars_for_matches(matches, pattern)
    local available = {}

    for _, label in ipairs(word_labels) do
      if not disallowed[smart_case_fold(label, pattern)] then
        available[#available + 1] = label
      end
    end

    local available_lookup = {}
    for _, label in ipairs(available) do
      available_lookup[label] = true
    end

    local labeled = {}
    for _, match in ipairs(matches) do
      local preserved = used_labels[pos_id(match.pos, match.win)]
      if match.jumpable and preserved and available_lookup[preserved] then
        match.label = preserved
        labeled[#labeled + 1] = match
        available_lookup[preserved] = nil
        available = vim.tbl_filter(function(label)
          return label ~= preserved
        end, available)
      end
    end

    local assigned = {}
    for _, match in ipairs(labeled) do
      assigned[pos_id(match.pos, match.win)] = true
    end

    for _, match in ipairs(matches) do
      if #available == 0 then
        break
      end

      local id = pos_id(match.pos, match.win)
      if match.jumpable and not assigned[id] then
        match.label = available[1]
        labeled[#labeled + 1] = match
        table.remove(available, 1)
      end
    end

    local next_used_labels = {}
    for _, match in ipairs(labeled) do
      if match.label and match.label:lower() == match.label then
        next_used_labels[pos_id(match.pos, match.win)] = match.label
      end
    end

    return labeled, next_used_labels
  end

  local function render_backdrop(buffer, win)
    local info = visible_window_info(win)
    if not info then
      return
    end

    local max_row = math.min(info.botline, vim.api.nvim_buf_line_count(buffer))
    for row = info.topline, max_row do
      local line = position.line_text(buffer, row)
      vim.api.nvim_buf_set_extmark(buffer, namespace, row - 1, 0, {
        end_row = row - 1,
        end_col = #line,
        hl_group = "HelixFlashBackdrop",
        hl_eol = true,
        strict = false,
        priority = 6000,
      })
    end
  end

  local function render_matches(matches, opts)
    local queued_label_extmarks = {}
    local queued_label_order = {}
    local word_jump = opts.word_jump
    local label_hl = word_jump and { "ErrorMsg", "HelixFlashJumpLabel" } or "HelixFlashLabel"
    local current_hl = word_jump and "HelixFlashJumpCurrent" or "HelixFlashCurrent"

    local function queue_label(buffer, row0, col0, label, style)
      style = style or "overlay"
      local id = string.format("%d:%d:%d:%s", buffer, row0, col0, style)
      local queued = queued_label_extmarks[id]
      if not queued then
        queued = {
          buffer = buffer,
          row0 = row0,
          col0 = col0,
          style = style,
          virt_text = {},
        }
        queued_label_extmarks[id] = queued
        queued_label_order[#queued_label_order + 1] = queued
      end
      queued.virt_text[#queued.virt_text + 1] = { label, label_hl }
    end

    local function flush_labels()
      for _, queued in ipairs(queued_label_order) do
        vim.api.nvim_buf_set_extmark(queued.buffer, namespace, queued.row0, queued.col0, {
          virt_text = queued.virt_text,
          virt_text_pos = queued.style,
          hl_mode = word_jump and "replace" or "combine",
          strict = false,
          priority = 6200,
        })
      end
    end

    local function label_overlay_pos(buffer, pos, side)
      if side == "before" then
        local prev = position.prev_pos(buffer, pos)
        if same_pos(prev, pos) then
          return pos
        end
        return prev
      end

      local next_pos = position.next_pos(buffer, pos)
      if same_pos(next_pos, pos) then
        return pos
      end
      return next_pos
    end

    local function label_render_point(buffer, pos, style, side)
      if style == "overlay" and side then
        return position.byte_before_cell(buffer, label_overlay_pos(buffer, pos, side))
      end
      if side == "after" then
        return position.byte_after_cell(buffer, pos)
      end
      return position.byte_before_cell(buffer, pos)
    end

    local function render_point_highlight(buffer, pos, hl_group, priority)
      local point_row0, point_col = position.byte_before_cell(buffer, pos)
      local point_end_row0, point_end_col = position.byte_after_cell(buffer, pos)
      vim.api.nvim_buf_set_extmark(buffer, namespace, point_row0, point_col, {
        end_row = point_end_row0,
        end_col = point_end_col,
        hl_group = hl_group,
        strict = false,
        priority = priority,
      })
    end

    for _, match in ipairs(matches) do
      local buffer = match.buffer
      local end_pos = match.end_pos or match.pos
      local start_row0, start_col, end_row0, end_col
      if word_jump then
        start_row0, start_col = match.pos[1] - 1, match.start_byte
        end_row0, end_col = start_row0, match.end_byte
      else
        start_row0, start_col = position.byte_before_cell(buffer, match.pos)
        end_row0, end_col = position.byte_after_cell(buffer, end_pos)
      end
      local enter_target = match == opts.enter_target
      local hl_group = (match.current or enter_target) and current_hl or "HelixFlashTarget"
      local should_highlight = match.highlight
      if should_highlight == nil then
        should_highlight = true
      end

      if should_highlight then
        vim.api.nvim_buf_set_extmark(buffer, namespace, start_row0, start_col, {
          end_row = end_row0,
          end_col = end_col,
          hl_group = hl_group,
          strict = false,
          priority = enter_target and 6101 or 6100,
        })
      end

      if match.label then
        local label_style = match.label_style or "overlay"
        local rendered_label_points = {}

        local function queue_label_once(row0, col0)
          local id = string.format("%d:%d:%d:%s", buffer, row0, col0, label_style)
          if rendered_label_points[id] then
            return
          end
          rendered_label_points[id] = true
          queue_label(buffer, row0, col0, match.label, label_style)
        end

        if match.label_before then
          local before_row0, before_col = label_render_point(buffer, match.pos, label_style, "before")
          queue_label_once(before_row0, before_col)
        end

        if word_jump then
          queue_label_once(end_row0, end_col)
        elseif not next(rendered_label_points) then
          queue_label_once(start_row0, start_col)
        end

        if match.label_after or match.label_at_end then
          local end_label_row0
          local end_label_col
          if match.label_after then
            end_label_row0, end_label_col = label_render_point(buffer, end_pos, label_style, "after")
          else
            end_label_row0, end_label_col = position.byte_before_cell(buffer, end_pos)
          end
          queue_label_once(end_label_row0, end_label_col)
        end
      end

      if match.cursor_pos then
        render_point_highlight(buffer, match.cursor_pos, "HelixFlashCursor", 6300)
      end
    end

    flush_labels()
  end

  local function collect_buffers(matches, wins)
    local buffers = {}
    local seen = {}

    for _, win in ipairs(wins) do
      local buffer = vim.api.nvim_win_get_buf(win)
      if not seen[buffer] then
        buffers[#buffers + 1] = buffer
        seen[buffer] = true
      end
    end

    for _, match in ipairs(matches) do
      if not seen[match.buffer] then
        buffers[#buffers + 1] = match.buffer
        seen[match.buffer] = true
      end
    end

    return buffers
  end

  local function render(wins, pattern, matches, opts)
    opts = opts or {}
    local buffers = collect_buffers(matches, wins)
    clear(buffers)
    if opts.backdrop ~= false then
      for _, win in ipairs(wins) do
        render_backdrop(vim.api.nvim_win_get_buf(win), win)
      end
    end
    render_matches(matches, opts)
    vim.api.nvim_echo({ { "flash: " .. pattern, "ModeMsg" } }, false, {})
    vim.cmd.redraw()
  end

  local function target_windows(multi_window)
    local current_win = vim.api.nvim_get_current_win()
    if not multi_window then
      return { current_win }
    end

    local wins = {}
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local config = vim.api.nvim_win_get_config(win)
      if config.relative == "" then
        wins[#wins + 1] = win
      end
    end
    return wins
  end

  local function ts_node_range_positions(buffer, node)
    local start_row, start_col, end_row, end_col = node:range()
    local range = range_module.from_byte_range(buffer, start_row, start_col, end_row, end_col)
    return range:start_cell(), range:end_cell()
  end

  local function collect_treesitter_matches(win, origin)
    local buffer = vim.api.nvim_win_get_buf(win)
    local line = position.line_text(buffer, origin[1])
    local byte_col0 = position.byte_col0_from_grapheme_col(line, origin[2])
    local ok, parser = pcall(vim.treesitter.get_parser, buffer)
    if not (ok and parser) then
      vim.notify(
        "No treesitter parser for this buffer with filetype=" .. vim.bo[buffer].filetype,
        vim.log.levels.WARN,
        { title = "flash" }
      )
      return {}
    end
    parser:parse()

    local nodes = {}
    parser:for_each_tree(function(tstree, tree)
      if not tstree then
        return
      end

      local node = tree:named_node_for_range({ origin[1] - 1, byte_col0, origin[1] - 1, byte_col0 }, {
        ignore_injections = true,
      })
      while node do
        nodes[#nodes + 1] = node
        node = node:parent()
      end
    end)

    local matches = {}
    local seen = {}
    for _, node in ipairs(nodes) do
      local start_pos, end_pos = ts_node_range_positions(buffer, node)
      local id = range_id(start_pos, end_pos, win)
      if not seen[id] then
        seen[id] = true
        matches[#matches + 1] = {
          win = win,
          buffer = buffer,
          pos = start_pos,
          end_pos = end_pos,
        }
      end
    end

    return matches
  end

  local function assign_treesitter_labels(matches, current_index)
    local labeled = {}
    local labels = vim.split(treesitter_label_alphabet, "")
    for index, candidate in ipairs(matches) do
      if not labels[index] then
        break
      end

      local match = vim.deepcopy(candidate)
      match.label = labels[index]
      match.current = index == current_index
      match.highlight = match.current
      match.label_style = "overlay"
      match.label_before = true
      match.label_after = true
      match.cursor_pos = match.current and match.end_pos or nil
      labeled[#labeled + 1] = match
    end
    return labeled
  end

  local function initial_treesitter_index(matches, current_entry)
    if not current_entry then
      return 1
    end

    for index, match in ipairs(matches) do
      if same_range(current_entry, match.pos, match.end_pos) then
        return math.min(index + 1, #matches)
      end
    end

    return 1
  end

  local function pick_visible_word_target(origin, multi_window)
    local win = vim.api.nvim_get_current_win()
    local wins = target_windows(multi_window)
    local pattern = ""
    local matches = {}
    local labeled = {}
    local used_labels = {}
    local render_opts = { word_jump = true }

    vim.api.nvim_set_hl(0, "HelixFlashJumpLabel", {
      bold = true,
      reverse = true,
      default = true,
    })
    render(wins, pattern, matches, render_opts)

    local ok, result = pcall(function()
      while true do
        local char = getcharstr()
        if not char then
          return nil
        end

        local key = key_code(char)
        if key == "<BS>" or key == "<C-h>" then
          if pattern ~= "" then
            pattern = vim.fn.strcharpart(pattern, 0, vim.fn.strchars(pattern) - 1)
          end
        elseif key == "<CR>" or key == "<Enter>" then
          if render_opts.enter_target then
            return render_opts.enter_target
          end
        elseif is_printable_char(char) then
          for _, match in ipairs(labeled) do
            if match.label == char then
              return match
            end
          end
          pattern = pattern .. char
        end

        matches = collect_visible_matches(wins, win, origin, pattern)
        render_opts.enter_target = matches[1]
        for _, match in ipairs(matches) do
          if match.jumpable then
            render_opts.enter_target = match
            break
          end
        end
        labeled, used_labels = assign_labels(matches, pattern, used_labels)
        render(wins, pattern, matches, render_opts)
      end
    end)

    clear(collect_buffers(matches, wins))
    vim.cmd.redraw()

    if not ok then
      error(result)
    end

    return result
  end

  local function pick_treesitter_target(origin, current_entry)
    local win = vim.api.nvim_get_current_win()
    local wins = { win }
    local matches = collect_treesitter_matches(win, origin)
    local current_index = initial_treesitter_index(matches, current_entry)
    if #matches == 0 then
      return nil
    end

    local function redraw()
      render(wins, "treesitter", assign_treesitter_labels(matches, current_index), { backdrop = false })
    end

    redraw()

    local ok, result = pcall(function()
      while true do
        local char = getcharstr()
        if not char then
          return nil
        end

        local key = key_code(char)
        if key == "n" then
          current_index = (current_index % #matches) + 1
        elseif key == "p" then
          current_index = ((current_index - 2 + #matches) % #matches) + 1
        elseif key == "<CR>" or key == "<Enter>" then
          local current = matches[current_index]
          if current then
            return {
              win = current.win,
              buffer = current.buffer,
              start_pos = current.pos,
              end_pos = current.end_pos,
            }
          end
        elseif is_printable_char(char) then
          for _, match in ipairs(assign_treesitter_labels(matches, current_index)) do
            if match.label == char then
              return {
                win = match.win,
                buffer = match.buffer,
                start_pos = match.pos,
                end_pos = match.end_pos,
              }
            end
          end
        end

        redraw()
      end
    end)

    clear(collect_buffers(assign_treesitter_labels(matches, current_index), wins))
    vim.cmd.redraw()

    if not ok then
      error(result)
    end

    return result
  end

  local function prepare_selection()
    local snapshot = state.capture_snapshot()
    if snapshot.extend_mode then
      state.set_preview_selection(snapshot.selection:into_single(), { sync_history = false })
    else
      state.clear_preview({ keep_insert_mode = true })
      state_module.move_cursor_to_pos(snapshot.selection:primary():cursor())
    end
    return snapshot
  end

  local function switch_window(win)
    if win ~= vim.api.nvim_get_current_win() then
      vim.api.nvim_set_current_win(win)
    end
  end

  local function select_span(buffer, first, last)
    local span = range_module.from_span_cells(buffer, first, last)
    state.set_preview_selection(selection_module.single(buffer, span), { sync_history = false })
  end

  function flash.jump()
    local snapshot = prepare_selection()
    local primary = snapshot.selection:primary()
    local target = pick_visible_word_target(primary:cursor(), not snapshot.extend_mode)
    if not target or not target.jumpable then
      state.restore_snapshot(snapshot)
      return
    end

    if snapshot.extend_mode and target.buffer ~= snapshot.buffer then
      vim.notify("flash jump across buffers is not supported in select mode", vim.log.levels.WARN)
      state.restore_snapshot(snapshot)
      return
    end

    switch_window(target.win)
    if snapshot.extend_mode then
      state.enter_extend_mode()
      select_span(target.buffer, primary:anchor_cell(), target.pos)
    else
      state.clear_preview({ keep_insert_mode = true })
      state_module.move_cursor_to_pos(target.pos)
    end
    push_snapshot(snapshot, "flash-jump", target.win)
  end

  function flash.select_syntax()
    local snapshot = prepare_selection()
    local primary = snapshot.selection:primary()
    local target = pick_treesitter_target(primary:cursor(), primary)
    if not target then
      state.restore_snapshot(snapshot)
      return
    end

    switch_window(target.win)
    select_span(target.buffer, target.start_pos, target.end_pos)
    if snapshot.extend_mode then
      state.enter_extend_mode()
    else
      state.exit_extend_mode()
    end
  end

  return flash
end

return M
