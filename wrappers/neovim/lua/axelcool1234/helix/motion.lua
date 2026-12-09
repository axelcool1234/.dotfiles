local state_module = require("axelcool1234.helix.state")
local position = require("axelcool1234.helix.position")
local range_module = require("axelcool1234.helix.range")
local selection_module = require("axelcool1234.helix.selection")
local vertical_selection = require("axelcool1234.helix.vertical_selection")
local word = require("axelcool1234.helix.word")
local find_char = require("axelcool1234.helix.find_char")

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

  local function move_to_column(column, target_row, goal_display_col)
    local source = state.preview_selection()
    local extend = state.extend_mode_active()
    -- A one-range preview retained after insert remains the source of truth.
    if not extend and not source then
      local row = target_row or vim.api.nvim_win_get_cursor(0)[1]
      if column == 1 then
        vim.api.nvim_win_set_cursor(0, { row, 0 })
      else
        state_module.move_cursor_to_pos({ row, column })
      end
      return
    end

    source = source or state.current_selection()
    local ranges = {}
    for index, entry in ipairs(source.ranges) do
      local target = { target_row or entry:cursor()[1], column }
      local moved = extend and range_module.from_span_cells(source.buffer, entry:anchor_cell(), target)
        or range_module.cursor_cell(source.buffer, target)
      moved.goal_display_col = goal_display_col
      ranges[index] = moved
    end
    publish_ranges(source, ranges)
    if not extend then
      state.exit_extend_mode()
    end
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
    local source_selection = state.current_selection()
    local extend = state.extend_mode_active()
    local delta, initial_view = scroll_view_delta(direction, amount)
    local entries = vertical_selection.move(source_selection, direction * amount, extend)

    local final_view = vim.deepcopy(initial_view)
    final_view.topline = initial_view.topline + delta
    local primary = entries[source_selection.primary_index]
    final_view.lnum, final_view.col = unpack(state_module.buffer_cursor_pos(source_selection.buffer, primary:cursor()))
    if final_view.curswant ~= nil then
      final_view.curswant = math.max(primary.goal_display_col - 1, 0)
    end

    if source_selection:len() > 1 or extend then
      publish_ranges(source_selection, entries)
      vim.fn.winrestview(final_view)
      if not extend then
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
    move_to_column(1, vim.api.nvim_buf_line_count(0))
  end

  function motion.goto_line()
    local last_row = vim.api.nvim_buf_line_count(0)
    local target_row = vim.v.count > 0 and math.min(vim.v.count, last_row) or last_row
    move_to_column(1, target_row)
  end

  function motion.goto_file_start()
    move_to_column(1, math.min(vim.v.count1, vim.api.nvim_buf_line_count(0)), 1)
  end

  function motion.goto_line_start()
    move_to_column(1, nil, 1)
  end

  function motion.goto_column()
    -- Helix counts graphemes, including the newline cell at a short line's end.
    move_to_column(vim.v.count1)
  end

  function motion.apply_word(target, count_override)
    local buffer = vim.api.nvim_get_current_buf()
    local count = count_override or vim.v.count1
    local extend = state.extend_mode_active()
    local bounds, backward = word.motion(buffer, target, count)
    local selection = state.current_selection():transform(function(source)
      if backward and source.head.row == 1 and source.head.col == 0 then
        return source
      end
      local anchor, cursor = bounds(source:cursor())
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
    local find = find_char.motion(buffer, kind, char, count_override or vim.v.count1)
    if not find then
      return
    end

    local extend = state.extend_mode_active()
    local matched_any = false

    local selection = state.current_selection():transform(function(source)
      local cursor = source:cursor()
      local target = find(cursor)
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
    if keys == "h" or keys == "l" then
      local direction = keys == "l" and 1 or -1
      return function()
        local offset = direction * vim.v.count1
        local buffer = vim.api.nvim_get_current_buf()
        local extend = state.extend_mode_active()
        if not extend and not state.preview_active() then
          local target = position.offset_cell(buffer, state_module.current_pos_1indexed(), offset)
          if target[1] > position.line_count(buffer) then
            -- The Neovim cursor projects logical EOF onto the last physical row.
            state.set_preview_selection(selection_module.single(buffer, cursor_cell(target)))
          else
            state_module.move_cursor_to_pos(target)
          end
          return
        end

        local source = state.current_selection()
        local entries = {}
        for index, entry in ipairs(source.ranges) do
          local target = position.offset_cell(buffer, entry:cursor(), offset)
          entries[index] = extend and span_from_cells(entry:anchor_cell(), target) or cursor_cell(target)
        end
        publish_ranges(source, entries)
        if not extend then
          state.exit_extend_mode()
        end
      end
    end

    if keys == "j" or keys == "k" then
      local direction = keys == "j" and 1 or -1
      return function()
        local count = vim.v.count1
        local extend = state.extend_mode_active()
        if not extend and not state.preview_active() then
          run_normal_motion(keys, count)
          return
        end

        local source = state.current_selection()
        publish_ranges(source, vertical_selection.move(source, direction * count, extend))
        if not extend then
          state.exit_extend_mode()
        end
      end
    end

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
