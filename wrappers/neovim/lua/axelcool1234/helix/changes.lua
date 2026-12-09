local position = require("axelcool1234.helix.position")
local range = require("axelcool1234.helix.range")
local selection = require("axelcool1234.helix.selection")
local repeat_module = require("axelcool1234.helix.repeat_motion")

local M = {}
local after_start = { key = "first", bound = "upper" }
local before_end = { key = "last" }

function M.index(buffer, hunks)
  local last_row = position.line_count(buffer)
  local logical_last = position.logical_line_count(buffer)
  local index = {}
  for i, hunk in ipairs(hunks) do
    local added = hunk.added
    if added.count == 0 then
      -- Git describes a deletion by the line before it. The selection
      -- belongs at the following line, including the logical row at EOF.
      local first = math.min(added.start + 1, logical_last)
      index[i] = { first = first, last = first, deletion = added.start < last_row or logical_last > last_row }
    else
      index[i] = {
        first = math.min(added.start, last_row),
        last = math.min(added.start + added.count - 1, last_row),
      }
    end
  end
  return index
end

function M.target(index, row, forward, count)
  if forward then
    local first = vim.list.bisect(index, { first = row }, after_start)
    return index[first] and index[math.min(first + count - 1, #index)]
  end
  local last = vim.list.bisect(index, { last = row }, before_end) - 1
  return index[last] and index[math.max(last - count + 1, 1)]
end

local function hunk_range(buffer, hunk, backward)
  if not hunk.deletion then
    return range.full_lines(buffer, hunk.first, hunk.last, backward)
  end
  local start = position.boundary(hunk.first, 0)
  if hunk.first > position.line_count(buffer) then
    return range.empty(buffer, start)
  end
  local finish = position.boundary_after_cell(buffer, { hunk.first, 1 })
  return backward and range.from_boundaries(buffer, finish, start) or range.from_boundaries(buffer, start, finish)
end

local function load_hunks(buffer)
  local hunks = require("gitsigns").get_hunks(buffer)
  if not hunks then
    vim.notify("Diff is not available in current buffer", vim.log.levels.WARN)
    return
  end
  if #hunks > 0 then
    return M.index(buffer, hunks)
  end
end

function M.textobject(buffer)
  local index = load_hunks(buffer)
  if not index then
    return
  end

  return function(entry)
    local row = entry:cursor_row()
    local hunk = index[vim.list.bisect(index, { first = row }, after_start) - 1]
    if hunk and row <= hunk.last then
      local backward = not hunk.deletion and entry:direction() < 0
      return hunk_range(buffer, hunk, backward)
    end
    return entry
  end
end

function M.new(opts)
  local state = opts.state

  local function jump_relative(kind, count, repetitions)
    local buffer = vim.api.nvim_get_current_buf()
    local index = load_hunks(buffer)
    if not index then
      return
    end
    local forward = kind == "next"
    for _ = 1, repetitions do
      local before = opts.capture()
      local found = false
      local updated = before.selection:transform(function(entry)
        local target = M.target(index, entry:cursor_row(), forward, count)
        if not target then
          return entry
        end
        found = true
        local changed = hunk_range(buffer, target, not forward)
        if not before.extend_mode then
          return changed
        end
        local anchor = entry:anchor_cell()
        local finish = changed:end_cell()
        local head = position.compare_cells(finish, anchor) < 0 and changed:start_cell() or finish
        return range.from_span_cells(buffer, anchor, head)
      end)
      if not found then
        break
      end
      state.set_preview_selection(updated)
      opts.push_if_moved(before, "change")
    end
  end

  return function(kind)
    if kind == "first" or kind == "last" then
      local buffer = vim.api.nvim_get_current_buf()
      local index = load_hunks(buffer)
      if index then
        local before = opts.capture()
        local hunk = kind == "first" and index[1] or index[#index]
        state.set_preview_selection(selection.single(buffer, hunk_range(buffer, hunk, false)))
        opts.push_if_moved(before, "change")
      end
      return
    end

    local count = vim.v.count1
    opts.repeat_motion.remember_counted(function(repetitions)
      jump_relative(kind, count, repetitions)
    end, function(repetitions)
      jump_relative(repeat_module.opposite(kind), count, repetitions)
    end)
    jump_relative(kind, count, 1)
  end
end

return M
