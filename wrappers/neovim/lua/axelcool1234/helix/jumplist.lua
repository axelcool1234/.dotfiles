local position = require("axelcool1234.helix.position")
local transaction_module = require("axelcool1234.helix.transaction")

local M = {}
local namespace = vim.api.nvim_create_namespace("axelcool1234-helix-jumplist")
local replacements = require("axelcool1234.helix.jump_replacements").new(namespace)

local function snapshots_equal(left, right)
  return left ~= nil and right ~= nil
    and left.buffer == right.buffer
    and left.selection:has_same_positions(right.selection)
end

function M.new(opts)
  local capture = assert(opts.capture, "jumplist capture callback is required")
  local restore = assert(opts.restore, "jumplist restore callback is required")
  local snapshot_limit = opts.snapshot_limit or 200
  local current_win = opts.current_win or function()
    return vim.api.nvim_get_current_win()
  end
  local views = {}
  local jumplist = {}

  local function view_for(win)
    local view = views[win]
    if not view then
      view = { jumps = {}, current = 1 }
      views[win] = view
    end
    return view
  end

  local function create_jump(snapshot, reason)
    return {
      buffer = snapshot.buffer,
      changedtick = vim.api.nvim_buf_get_changedtick(snapshot.buffer),
      endofline = vim.bo[snapshot.buffer].endofline,
      owners = 1,
      tracker = transaction_module.track_selection(snapshot.selection, {
        affinity = "inside",
        namespace = namespace,
        fallback = false,
      }),
      release_watch = replacements.watch(snapshot.buffer),
      had_preview = snapshot.had_preview == true,
      reason = reason,
    }
  end

  local function cleanup_jump(jump)
    jump.owners = jump.owners - 1
    if jump.owners == 0 then
      jump.release_watch()
      if vim.api.nvim_buf_is_valid(jump.buffer) then
        jump.tracker:clear()
      end
    end
  end

  local function remove_jump(view, index)
    cleanup_jump(table.remove(view.jumps, index))
    if index < view.current then
      view.current = view.current - 1
    end
  end

  local function resolve_snapshot(jump)
    if not jump or not jump.buffer or not vim.api.nvim_buf_is_valid(jump.buffer) then
      return nil
    end
    replacements.flush(jump.buffer)
    local selection = jump.tracker:resolve_selection({ keep = true, expand_collapsed = true })
    if not selection then
      return nil
    end
    local snapshot = {
      buffer = jump.buffer,
      selection = selection,
      had_preview = jump.had_preview,
    }
    snapshot.cursor_pos = snapshot.selection:primary():cursor()
    return snapshot
  end

  local function cleanup_invalid_entries(view)
    -- Read jump marks once per buffer. Only navigation and listing need the
    -- selection geometry, so validation just checks that their IDs still exist.
    local ids_by_buffer = {}
    for index = #view.jumps, 1, -1 do
      local jump = view.jumps[index]
      local ids = ids_by_buffer[jump.buffer]
      if not ids then
        ids = {}
        if vim.api.nvim_buf_is_valid(jump.buffer) then
          for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(jump.buffer, namespace, 0, -1, {})) do
            ids[mark[1]] = true
          end
        end
        ids_by_buffer[jump.buffer] = ids
      end
      if not jump.tracker:has_all_marks(ids) then
        remove_jump(view, index)
      end
    end
    view.current = math.max(1, math.min(view.current, #view.jumps + 1))
  end

  local function prune(view)
    local removed = 0
    while #view.jumps > snapshot_limit do
      remove_jump(view, 1)
      removed = removed + 1
    end
    return removed
  end

  local function push_snapshot_to_view(view, snapshot, reason)
    for index = #view.jumps, view.current, -1 do
      remove_jump(view, index)
    end
    local normalized = vim.tbl_extend("force", snapshot, { selection = snapshot.selection:copy() })
    local previous = resolve_snapshot(view.jumps[#view.jumps])
    if previous and snapshots_equal(previous, normalized) then
      view.current = #view.jumps + 1
      return false, 0
    end
    view.jumps[#view.jumps + 1] = create_jump(normalized, reason)
    view.current = #view.jumps + 1
    return true, prune(view)
  end

  function jumplist.push_snapshot(snapshot, reason, win)
    if not snapshot or not snapshot.buffer or not vim.api.nvim_buf_is_valid(snapshot.buffer) then
      return false
    end
    local view = view_for(win or current_win())
    cleanup_invalid_entries(view)
    return push_snapshot_to_view(view, snapshot, reason)
  end

  function jumplist.push_current(reason)
    return jumplist.push_snapshot(capture(), reason)
  end

  function jumplist.jump_backward(count)
    local view = view_for(current_win())
    cleanup_invalid_entries(view)
    local live_snapshot = capture()
    local target = view.current - (count or 1)
    if target < 1 then
      return false
    end
    if view.current == #view.jumps + 1 then
      local _, removed = push_snapshot_to_view(view, live_snapshot, "live")
      target = target - removed
      if target < 1 then
        return false
      end
    end
    local snapshot = resolve_snapshot(view.jumps[target])
    if snapshot and snapshots_equal(live_snapshot, snapshot) then
      target = target - 1
      if target < 1 then
        return false
      end
      snapshot = resolve_snapshot(view.jumps[target])
    end
    if not snapshot then
      return false
    end
    view.current = target
    restore(snapshot)
    return true
  end

  function jumplist.jump_forward(count)
    local view = view_for(current_win())
    cleanup_invalid_entries(view)
    local target = view.current + (count or 1)
    if target > #view.jumps then
      return false
    end
    local snapshot = resolve_snapshot(view.jumps[target])
    if not snapshot then
      return false
    end
    view.current = target
    restore(snapshot)
    return true
  end

  function jumplist.jump_to(index)
    local view = view_for(current_win())
    cleanup_invalid_entries(view)
    if view.current == #view.jumps + 1 then
      push_snapshot_to_view(view, capture(), "live")
    end
    local snapshot = resolve_snapshot(view.jumps[index])
    if not snapshot then
      return false
    end
    view.current = index
    restore(snapshot)
    return true
  end

  function jumplist.items()
    local view = view_for(current_win())
    cleanup_invalid_entries(view)
    local items, names = {}, {}
    for index = #view.jumps, 1, -1 do
      local snapshot = resolve_snapshot(view.jumps[index])
      if snapshot then
        local cursor_pos = snapshot.cursor_pos
        local line = cursor_pos and position.line_text(snapshot.buffer, cursor_pos[1]) or ""
        local label = vim.trim(line)
        if label == "" then
          label = "<blank line>"
        end
        local name = names[snapshot.buffer]
        if not name then
          name = vim.api.nvim_buf_get_name(snapshot.buffer)
          name = name == "" and "[No Name]" or vim.fn.fnamemodify(name, ":~:.")
          names[snapshot.buffer] = name
        end
        items[#items + 1] = {
          index = index,
          buffer = snapshot.buffer,
          filename = name,
          cursor_pos = cursor_pos,
          line = label,
          is_current = view.current == index,
          selection_count = snapshot.selection:len(),
          reason = view.jumps[index].reason,
        }
      end
    end
    return items
  end

  function jumplist.remove_buffer(buffer)
    for _, view in pairs(views) do
      for index = #view.jumps, 1, -1 do
        local jump = view.jumps[index]
        if jump.buffer == buffer then
          remove_jump(view, index)
        end
      end
      view.current = math.min(view.current, #view.jumps + 1)
    end
  end

  function jumplist.remove_view(win)
    local view = views[win]
    if not view then
      return
    end
    for _, jump in ipairs(view.jumps) do
      cleanup_jump(jump)
    end
    views[win] = nil
  end

  function jumplist.clone_view(source_win, target_win)
    local source = views[source_win]
    if not source or source_win == target_win then
      return false
    end
    cleanup_invalid_entries(source)
    jumplist.remove_view(target_win)
    local target = view_for(target_win)
    local buffers = {}
    for _, jump in ipairs(source.jumps) do
      local current = buffers[jump.buffer]
      if not current then
        current = {
          changedtick = vim.api.nvim_buf_get_changedtick(jump.buffer),
          endofline = vim.bo[jump.buffer].endofline,
        }
        buffers[jump.buffer] = current
      end
      if current.changedtick == jump.changedtick and current.endofline == jump.endofline then
        jump.owners = jump.owners + 1
        target.jumps[#target.jumps + 1] = jump
      else
        -- Resolve edited entries before cloning so a collapsed or merged
        -- selection starts tracking from its current shape in the new view.
        local snapshot = resolve_snapshot(jump)
        if snapshot then
          target.jumps[#target.jumps + 1] = create_jump(snapshot, jump.reason)
        end
      end
    end
    target.current = math.min(source.current, #target.jumps + 1)
    return true
  end

  return jumplist
end

return M
