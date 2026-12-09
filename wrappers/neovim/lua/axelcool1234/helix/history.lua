local M = {}
local position = require("axelcool1234.helix.position")
local undo_steps = require("axelcool1234.helix.undo_steps")
local redo_key = vim.keycode("<C-R>")

function M.new(opts)
  local state = opts.state
  local snapshot_limit = opts.snapshot_limit or 200
  local histories = {}

  local history = {}

  local function close_undo_block()
    -- API buffer edits otherwise remain in the current undo block until
    -- Neovim waits for input. Reassigning the global value is the documented
    -- way to close that block without changing or clearing undo history.
    vim.go.undolevels = vim.go.undolevels
  end

  local function history_for_buffer(buffer)
    local existing = histories[buffer]
    if existing then
      return existing
    end

    local created = {
      seqs = {},
      snapshots = {},
      transitions = {},
    }
    histories[buffer] = created
    return created
  end

  local function seq_index(buffer_history, seq)
    for index, existing in ipairs(buffer_history.seqs) do
      if existing == seq then
        return index
      end
    end

    return nil
  end

  local function truncate_after_index(buffer_history, index)
    for remove_index = #buffer_history.seqs, index + 1, -1 do
      local seq = table.remove(buffer_history.seqs, remove_index)
      buffer_history.snapshots[seq] = nil
      buffer_history.transitions[seq] = nil
    end
  end

  local function prune_history(buffer)
    local buffer_history = history_for_buffer(buffer)
    while #buffer_history.seqs > snapshot_limit do
      local seq = table.remove(buffer_history.seqs, 1)
      buffer_history.snapshots[seq] = nil
      buffer_history.transitions[seq] = nil
    end
  end

  local function snapshot_from(selection)
    -- A zero-byte buffer can have 'endofline' set even without a final LF.
    return { selection = selection, endofline = position.has_final_newline(selection.buffer) }
  end

  local function record_snapshot(buffer, seq, snapshot, branch_from_seq)
    local buffer_history = history_for_buffer(buffer)
    local branch_index = branch_from_seq and seq_index(buffer_history, branch_from_seq) or nil
    if branch_index and seq ~= branch_from_seq and branch_index < #buffer_history.seqs then
      truncate_after_index(buffer_history, branch_index)
    end

    local existing_index = seq_index(buffer_history, seq)

    buffer_history.snapshots[seq] = snapshot
    if not existing_index then
      table.insert(buffer_history.seqs, seq)
    end
    prune_history(buffer)
    return true
  end

  function history.begin_change(selection)
    local buffer = vim.api.nvim_get_current_buf()
    close_undo_block()
    local seq = vim.fn.changenr()
    local snapshot = snapshot_from(selection:copy())
    return {
      before_seq = seq,
      before_snapshot = snapshot,
      buffer = buffer,
      stored = record_snapshot(buffer, seq, snapshot),
    }
  end

  function history.finish_change(change)
    if not change or not change.stored then
      return false
    end

    if not vim.api.nvim_buf_is_valid(change.buffer) or vim.api.nvim_get_current_buf() ~= change.buffer then
      return false
    end

    local after_seq = vim.fn.changenr()
    if after_seq == change.before_seq then
      return false
    end

    local snapshot = snapshot_from(state.current_selection())
    if not record_snapshot(change.buffer, after_seq, snapshot, change.before_seq) then
      return false
    end

    history_for_buffer(change.buffer).transitions[after_seq] = {
      parent_seq = change.before_seq,
      before = change.before_snapshot,
      after = snapshot,
    }
    return true
  end

  local function capture_current_seq(selection)
    local buffer = vim.api.nvim_get_current_buf()
    if not vim.api.nvim_buf_is_valid(buffer) then
      return false
    end

    -- The state owns this resolved selection. Copy the normalized ranges
    -- without reprojecting them through the buffer just to record history.
    local copy = selection and vim.deepcopy(selection, true) or state.current_selection()
    return record_snapshot(buffer, vim.fn.changenr(), snapshot_from(copy))
  end

  function history.attach()
    state.set_history_sync(capture_current_seq)
  end

  function history.undo_scope(selection)
    local change = history.begin_change(selection)
    local finished = false

    local function finish()
      if finished then
        return false
      end

      finished = true
      return history.finish_change(change)
    end

    return {
      commit_now = finish,
      lifecycle = function(join_previous_change)
        return {
          on_finish = finish,
          join_previous_change = join_previous_change == true,
        }
      end,
    }
  end

  local function restore_after_jump(before_seq, after_seq)
    local buffer = vim.api.nvim_get_current_buf()
    local buffer_history = history_for_buffer(buffer)
    local snapshot = nil
    local before_index = seq_index(buffer_history, before_seq)
    local after_index = seq_index(buffer_history, after_seq)
    if before_index and after_index and after_index < before_index then
      local child_seq = buffer_history.seqs[after_index + 1]
      local transition = child_seq and buffer_history.transitions[child_seq] or nil
      if transition and transition.parent_seq == after_seq then
        snapshot = transition.before
      end
    elseif before_index and after_index and after_index > before_index then
      local transition = buffer_history.transitions[after_seq]
      if transition then
        snapshot = transition.after
      end
    end

    snapshot = snapshot or buffer_history.snapshots[after_seq]
    if not snapshot then
      return false
    end

    vim.bo[buffer].endofline = snapshot.endofline
    state.set_preview_selection(snapshot.selection:copy(), { sync_history = false })
    return true
  end

  local function apply_native_jump(command, opts)
    local before_seq = vim.fn.changenr()
    pcall(command, opts)

    local after_seq = vim.fn.changenr()
    if before_seq ~= after_seq and not restore_after_jump(before_seq, after_seq) and state.preview_active() then
      state.clear_preview({ keep_extend_mode = true })
    end
  end

  local function step(key, count, direction)
    -- A count on native u or CTRL-R walks the active branch, including edits
    -- that have no selection snapshot. :undo N selects an absolute revision.
    -- Native u reduces its count to one when the current block is still open.
    close_undo_block()
    local transitions = history_for_buffer(vim.api.nvim_get_current_buf()).transitions
    local steps = undo_steps.count(transitions, count or 1, direction)
    apply_native_jump(vim.cmd.normal, { bang = true, args = { tostring(math.max(steps, 1)) .. key } })
  end

  function history.undo(count_override)
    step("u", count_override, -1)
  end

  function history.redo(count_override)
    step(redo_key, count_override, 1)
  end

  function history.earlier(count_override)
    apply_native_jump(vim.cmd.earlier, { args = { tostring(count_override or 1) } })
  end

  function history.later(count_override)
    apply_native_jump(vim.cmd.later, { args = { tostring(count_override or 1) } })
  end

  function history.clear_buffer(buffer)
    histories[buffer] = nil
  end

  return history
end

return M
