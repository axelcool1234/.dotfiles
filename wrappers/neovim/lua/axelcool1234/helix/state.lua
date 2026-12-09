local M = {}
local position = require("axelcool1234.helix.position")
local range_module = require("axelcool1234.helix.range")
local selection_module = require("axelcool1234.helix.selection")
local selection_preview = require("axelcool1234.helix.selection_preview")
local transaction_module = require("axelcool1234.helix.transaction")

local function current_buffer()
  return vim.api.nvim_get_current_buf()
end

local function current_window()
  return vim.api.nvim_get_current_win()
end

function M.current_pos_1indexed()
  local row, col0 = unpack(vim.api.nvim_win_get_cursor(0))
  local line = position.line_text(0, row)
  return { row, position.grapheme_col_from_byte_col0(line, col0) }
end

function M.buffer_cursor_pos(buffer, pos)
  local row, col = position.boundary_to_byte(buffer, position.boundary_before_cell(buffer, pos))
  return { row + 1, col }
end

function M.move_cursor_to_pos(pos)
  vim.api.nvim_win_set_cursor(0, M.buffer_cursor_pos(current_buffer(), pos))
end

function M.set_native_goal_column(display_col)
  vim.fn.winrestview({ curswant = display_col - 1 })
end

function M.new(opts)
  local preview = selection_preview.new()
  local updating_preview = false
  local state = {
    view_selections = {},
    extend_mode = false,
    insert_mode = false,
    consume_escape_once = false,
    sync_history_state = opts.sync_history_state,
    refresh_statusline = opts.refresh_statusline,
  }

  vim.g.helix_mode_label = vim.g.helix_mode_label or "NORMAL"

  local function view_bucket(win, create)
    win = win or current_window()
    local bucket = state.view_selections[win]
    if not bucket and create then
      bucket = {}
      state.view_selections[win] = bucket
    end
    return bucket
  end

  local function view_selection(win, buffer)
    local bucket = view_bucket(win, false)
    return bucket and bucket[buffer or current_buffer()]
  end

  local function clear_tracking(saved)
    if saved and saved.tracker then
      saved.tracker:clear()
    end
  end

  local function store_selection(win, selection)
    local buffer = selection.buffer
    local bucket = view_bucket(win, true)
    clear_tracking(bucket[buffer])
    local saved = {
      buffer = buffer,
      changedtick = vim.api.nvim_buf_get_changedtick(buffer),
      endofline = vim.bo[buffer].endofline,
      tracker = transaction_module.track_selection(selection, { affinity = "inside" }),
    }
    bucket[buffer] = saved
    return saved
  end

  local function resolve_selection(saved)
    if not saved or not vim.api.nvim_buf_is_loaded(saved.buffer) then
      return
    end
    local tick = vim.api.nvim_buf_get_changedtick(saved.buffer)
    local endofline = vim.bo[saved.buffer].endofline
    if saved.resolved_tick == tick and saved.resolved_endofline == endofline then
      return saved.selection
    end

    local selection = saved.tracker:resolve_selection({ keep = true, strict = true })
    if selection and tick ~= saved.changedtick then
      for _, range in ipairs(selection.ranges) do
        range.goal_display_col = nil
      end
    end
    -- 'endofline' changes the logical EOF boundary without changing the tick.
    saved.resolved_tick = tick
    saved.resolved_endofline = endofline
    saved.selection = selection
    return selection
  end

  local function active_selection()
    return resolve_selection(view_selection())
  end

  local function cursor_selection(buffer, pos)
    return selection_module.single(buffer, range_module.cursor_cell(buffer, pos))
  end

  local function refresh_mode_label()
    local label = "NORMAL"
    if state.insert_mode then
      label = "INSERT"
    elseif state.extend_mode then
      label = "SELECT"
    end
    if vim.g.helix_mode_label ~= label then
      vim.g.helix_mode_label = label
      state.refresh_statusline()
    end
  end

  function state.extend_mode_active()
    return state.extend_mode
  end

  function state.insert_mode_active()
    return state.insert_mode
  end

  function state.enter_extend_mode()
    state.extend_mode = true
    refresh_mode_label()
  end

  function state.exit_extend_mode()
    state.extend_mode = false
    refresh_mode_label()
  end

  function state.enter_insert_mode()
    state.insert_mode = true
    refresh_mode_label()
  end

  function state.exit_insert_mode(config)
    config = config or {}
    state.insert_mode = false
    if config.consume_escape_once == true then
      state.consume_escape_once = true
    end
    refresh_mode_label()
  end

  function state.consume_pending_escape()
    if not state.consume_escape_once then
      return false
    end
    state.consume_escape_once = false
    return true
  end

  function state.preview_active()
    return active_selection() ~= nil
  end

  function state.selection_for_view(win)
    return vim.deepcopy(resolve_selection(view_selection(win)), true)
  end

  function state.current_selection()
    return state.preview_selection() or cursor_selection(current_buffer(), M.current_pos_1indexed())
  end

  function state.preview_selection()
    -- Callers can change ranges. Keep the cached copy owned by this view.
    return vim.deepcopy(active_selection(), true)
  end

  function state.preview_primary_range()
    local selection = active_selection()
    if selection then
      return vim.deepcopy(selection:primary(), true)
    end
  end

  function state.primary_range()
    return state.preview_primary_range() or range_module.cursor_cell(current_buffer(), M.current_pos_1indexed())
  end

  function state.capture_snapshot()
    local buffer = current_buffer()
    local cursor = M.current_pos_1indexed()
    local preview = state.preview_selection()
    return {
      buffer = buffer,
      cursor_pos = cursor,
      selection = preview or cursor_selection(buffer, cursor),
      extend_mode = state.extend_mode,
      had_preview = preview ~= nil,
    }
  end

  function state.matches_snapshot(snapshot, check_cursor)
    local buffer = current_buffer()
    if not snapshot or snapshot.buffer ~= buffer or snapshot.extend_mode ~= state.extend_mode then
      return false
    end

    local preview = active_selection()
    if snapshot.had_preview ~= (preview ~= nil) then
      return false
    end
    local cursor = (check_cursor or not preview) and M.current_pos_1indexed()
    if check_cursor and not position.cells_equal(snapshot.cursor_pos, cursor) then
      return false
    end
    return snapshot.selection:has_same_positions(preview or cursor_selection(buffer, cursor))
  end

  function state.set_history_sync(callback)
    state.sync_history_state = callback
  end

  function state.clear_preview(config)
    config = config or {}
    preview.clear()
    local bucket = view_bucket(nil, false)
    if bucket then
      clear_tracking(bucket[current_buffer()])
      bucket[current_buffer()] = nil
    end

    if config.keep_extend_mode ~= true then
      state.extend_mode = false
    end
    if config.keep_insert_mode ~= true then
      state.insert_mode = false
    end
    refresh_mode_label()
  end

  function state.clear_preview_for_native_insert()
    if preview.buffer and not updating_preview and not state.insert_mode then
      state.clear_preview()
    end
  end

  function state.clear_displaced_preview()
    if not preview.buffer or updating_preview or state.extend_mode then
      return
    end
    local selection = active_selection()
    local expected = selection and M.buffer_cursor_pos(selection.buffer, selection:primary():cursor())
    if not expected or not vim.deep_equal(vim.api.nvim_win_get_cursor(0), expected) then
      state.clear_preview()
    end
  end

  function state.refresh_preview()
    local saved = view_selection()
    preview.render(resolve_selection(saved), false, saved and saved.tracker)
  end

  function state.activate_view(win)
    win = win or current_window()
    if win == current_window() then
      local saved = view_selection()
      local selection = resolve_selection(saved)
      if selection then
        M.move_cursor_to_pos(selection:primary():cursor())
      end
      preview.render(selection, false, saved and saved.tracker)
    end
  end

  state.deactivate_view = preview.clear

  function state.clone_view(source_win, target_win, restored_buffer)
    local source = view_bucket(source_win, false)
    if not source then
      return
    end
    for buffer, saved in pairs(source) do
      if buffer ~= restored_buffer then
        local selection = resolve_selection(saved)
        if selection then
          store_selection(target_win, selection)
        end
      end
    end
  end

  function state.forget_view(win)
    local bucket = view_bucket(win, false)
    for _, saved in pairs(bucket or {}) do
      clear_tracking(saved)
    end
    state.view_selections[win] = nil
    if win == current_window() then
      preview.clear()
    end
  end

  function state.forget_buffer(buffer)
    for _, bucket in pairs(state.view_selections) do
      local saved = bucket[buffer]
      if saved then
        clear_tracking(saved)
        bucket[buffer] = nil
      end
    end
    if preview.buffer == buffer then
      preview.clear()
    end
  end

  local function finish_preview_update(sync_history)
    if sync_history ~= false and state.sync_history_state then
      state.sync_history_state(active_selection())
    end

    vim.schedule(function()
      updating_preview = false
    end)
    return true
  end

  function state.set_preview_selection(selection, config)
    config = config or {}
    if not selection or #selection.ranges == 0 then
      return false
    end

    updating_preview = true
    local saved = store_selection(current_window(), selection)
    if config.keep_cursor ~= true then
      M.move_cursor_to_pos(selection:primary():cursor())
    end
    preview.render(selection, config.native_cursors, saved.tracker)
    return finish_preview_update(config.sync_history)
  end

  function state.change_preview_primary(transform)
    local saved = view_selection()
    local selection = resolve_selection(saved)
    if not selection or selection:len() <= 1 then
      return false
    end
    local previous = selection.primary_index
    local index = transform(previous, selection:len())
    if index == previous then
      return false
    end
    assert(selection.ranges[index], "primary index must identify an active range")
    selection.primary_index = index
    -- After an edit the resolved ranges can have a different order or count
    -- from the tracker. Install a fresh tracker before using the new index.
    if saved.changedtick ~= saved.resolved_tick or saved.endofline ~= saved.resolved_endofline
      or #saved.tracker.marks ~= selection:len()
    then
      return state.set_preview_selection(selection)
    end

    updating_preview = true
    saved.tracker.primary_index = index
    M.move_cursor_to_pos(selection:primary():cursor())
    preview.change_primary(selection, previous, saved.tracker)
    return finish_preview_update(true)
  end

  function state.restore_snapshot(snapshot)
    if not snapshot then
      return
    end

    state.clear_preview({ keep_insert_mode = true })
    local buffer = snapshot.buffer
    if buffer and buffer ~= current_buffer() and vim.api.nvim_buf_is_valid(buffer) then
      vim.api.nvim_win_set_buf(0, buffer)
    end

    -- BufEnter resets the mode while switching buffers.
    if snapshot.extend_mode then
      state.enter_extend_mode()
    end
    if snapshot.had_preview or snapshot.extend_mode or snapshot.selection:len() > 1 then
      state.set_preview_selection(snapshot.selection:copy(), { sync_history = false })
      if not snapshot.extend_mode then
        state.exit_extend_mode()
      end
    else
      M.move_cursor_to_pos(snapshot.cursor_pos)
    end
  end

  return state
end

return M
