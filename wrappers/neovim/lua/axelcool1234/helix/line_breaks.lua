local position = require("axelcool1234.helix.position")
local state_module = require("axelcool1234.helix.state")
local transaction = require("axelcool1234.helix.transaction")

local M = {}

function M.new(state, history, repeat_motion)
  local function add(direction, count_override)
    local count = count_override or vim.v.count1
    if count < 1 then
      return
    end
    repeat_motion.remember(function()
      add(direction, count)
    end, function()
      add(-direction, count)
    end)

    local selection = state.current_selection()
    local buffer = selection.buffer
    local had_preview = state.preview_active()
    local last_row = position.line_count(buffer)
    local counts = {}
    for _, entry in ipairs(selection.ranges) do
      local first, last = entry:line_span()
      local offset = direction > 0 and math.min(last, last_row) or first - 1
      counts[offset] = (counts[offset] or 0) + count
    end

    local change = history.undo_scope(selection)
    local tracker = transaction.track_selection(selection, { affinity = "inside", point_affinity = "after" })
    transaction.insert_line_breaks(buffer, counts)
    local updated = tracker:resolve_selection()
    local cursor = updated:primary():cursor()
    if had_preview or cursor[1] > position.line_count(buffer) then
      state.set_preview_selection(updated, { sync_history = false })
    else
      state_module.move_cursor_to_pos(cursor)
    end
    change.commit_now()
  end

  return add
end

return M
