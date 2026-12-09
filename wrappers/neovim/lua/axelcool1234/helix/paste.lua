local position = require("axelcool1234.helix.position")
local range = require("axelcool1234.helix.range")
local selections = require("axelcool1234.helix.selection")
local transaction = require("axelcool1234.helix.transaction")

local M = {}

function M.normalize_newlines(value)
  return (value:gsub("\r\n", "\n"):gsub("\r", "\n"))
end

function M.expand(values, length, count)
  local result = {}
  local last = values[#values]
  if last ~= nil then
    local repeated = {}
    for index = 1, length do
      local value = values[index] or last
      if count > 1 then
        repeated[value] = repeated[value] or value:rep(count)
        value = repeated[value]
      end
      result[index] = value
    end
  end
  return result
end

local function linewise(selection, values, after, preserve)
  local buffer = selection.buffer
  local insertions = {}
  local payloads = {}
  for index, entry in ipairs(selection.ranges) do
    local value = values[index]
    local payload = payloads[value]
    if not payload then
      local text = M.normalize_newlines(value)
      local lines = vim.split(text, "\n", { plain = true })
      payload = { text = text, breaks = #lines - 1, tail = #lines[#lines] }
      payloads[value] = payload
    end
    local first, last = entry:line_span()
    insertions[index] = { offset = after and last or first - 1, payload = payload }
  end

  local tracker = preserve and transaction.track_selection(selection, { affinity = "inside", point_affinity = "after" })
  local inserted = transaction.insert_linewise(buffer, insertions, not preserve)
  if tracker then
    return tracker:resolve_selection()
  end

  local entries = {}
  local function boundary(row, col)
    if col == 0 then
      return position.boundary(row + 1, 0)
    end
    return position.boundary_from_byte(buffer, row, col)
  end
  for index, span in ipairs(inserted) do
    local first = boundary(span.start_row, span.start_col)
    local last = boundary(span.end_row, span.end_col)
    if selection.ranges[index]:direction() < 0 then
      first, last = last, first
    end
    entries[index] = range.from_boundaries(buffer, first, last)
  end
  return selections.new(buffer, entries, selection.primary_index)
end

local function charwise(selection, values, after, preserve)
  local buffer = selection.buffer
  local edit = transaction.new(buffer)
  if preserve then
    edit:track_selection(selection, { affinity = after and "before" or "after" })
  end

  for index, entry in ipairs(selection.ranges) do
    local point = after and position.next_pos(buffer, entry:end_cell()) or entry:start_cell()
    local boundary = position.boundary_before_cell(buffer, point)
    if not preserve then
      edit:track_insertion(boundary)
    end
    edit:insert(boundary, values[index])
  end

  local result = edit:apply()
  return result.selection or selections.new(buffer, result.ranges, selection.primary_index)
end

function M.new(state, registers, history)
  return function(register, after)
    local selection = state.current_selection()
    local values = registers.read(register or registers.take_selected())
    if #values == 0 then
      return
    end
    local preserve = state.preview_active() and state.extend_mode_active()
    local apply = charwise
    for _, value in ipairs(values) do
      if value:match("[\r\n]$") then
        apply = linewise
        break
      end
    end
    local change = history.undo_scope(selection)
    local updated = apply(selection, M.expand(values, selection:len(), vim.v.count1), after, preserve)
    state.set_preview_selection(updated, { sync_history = false })
    if preserve then
      state.exit_extend_mode()
    end
    change.commit_now()
  end
end

return M
