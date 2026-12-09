local position = require("axelcool1234.helix.position")
local transaction = require("axelcool1234.helix.transaction")

local M = {}

local function plan(selection)
  local buffer = selection.buffer
  local gaps, widest = {}, {}
  local row, line, column, previous_width
  for index, entry in ipairs(selection.ranges) do
    local head = entry.head
    if head.row ~= row then
      row, column, previous_width = head.row, 0, 0
      line = position.line_text(buffer, row)
    end
    -- The directed head is a boundary. At the end of a forward selection
    -- its width includes the last grapheme, which can be a tab or wide cell.
    local width = position.display_width(line, head.col)
    column = column + 1
    local gap = width - previous_width
    gaps[index] = { column = column, width = gap }
    widest[column] = math.max(widest[column] or gap, gap)
    previous_width = width
  end

  local edit
  for index, gap in ipairs(gaps) do
    local padding = widest[gap.column] - gap.width
    if padding > 0 then
      edit = edit or transaction.new(buffer):track_selection(selection, { affinity = "inside", point_affinity = "after" })
      edit:insert(selection.ranges[index]:from(), (" "):rep(padding))
    end
  end
  return edit
end

function M.new(state, history)
  return function()
    local selection = state.current_selection()
    local ranges = selection.ranges
    for _, entry in ipairs(ranges) do
      if entry.anchor.row ~= entry.head.row then
        vim.notify("align cannot work with multi line selections", vim.log.levels.ERROR)
        return
      end
    end

    -- Each ordinal gap needs another row to compare against.
    if ranges[1].head.row ~= ranges[#ranges].head.row then
      local edit = plan(selection)
      if edit then
        local change = history.undo_scope(selection)
        state.set_preview_selection(edit:apply().selection, { sync_history = false })
        change.commit_now()
      end
    end
    state.exit_extend_mode()
  end
end

return M
