local position = require("axelcool1234.helix.position")
local transaction = require("axelcool1234.helix.transaction")

local M = {}

local function shifted(index, count, length)
  return (index - 1 + count) % length + 1
end

local function remember_columns(selection)
  local buffer = selection.buffer
  local lines = {}
  for _, range in ipairs(selection.ranges) do
    if range.goal_display_col == nil then
      local cursor = range:cursor()
      if range.visual_cursor then
        range.goal_display_col = position.display_col(buffer, cursor)
      else
        local row = cursor[1]
        local line = lines[row]
        if not line then
          line = position.line_text(buffer, row)
          lines[row] = line
        end
        range.goal_display_col = position.display_col_from_grapheme_col(line, cursor[2])
      end
    end
  end
end

function M.new(state, history)
  local commands = {}

  function commands.primary(direction)
    local count = vim.v.count1
    state.change_preview_primary(function(index, length)
      -- Helix wraps forward counts and saturates backward counts at the length.
      local step = direction == "forward" and count or -math.min(count, length)
      return shifted(index, step, length)
    end)
  end

  function commands.contents(direction)
    local selection = state.preview_selection()
    if not selection or selection:len() <= 1 then
      return
    end
    local length = selection:len()
    local amount = math.min(vim.v.count1, length)
    local step = direction == "forward" and amount or -amount
    local undo = history.undo_scope(selection)
    local contents = selection:texts()
    selection.primary_index = shifted(selection.primary_index, step, length)
    remember_columns(selection)
    local edit = transaction.replace_selection(selection, function(_, index)
      return contents[shifted(index, -step, length)]
    end)
    state.set_preview_selection(edit:apply().selection, { sync_history = false })
    undo.commit_now()
  end

  return commands
end

return M
