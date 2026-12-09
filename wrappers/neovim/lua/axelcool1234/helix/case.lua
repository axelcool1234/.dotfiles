local position = require("axelcool1234.helix.position")
local state_module = require("axelcool1234.helix.state")
local transaction = require("axelcool1234.helix.transaction")

local M = {}

local function upper(text)
  return vim.fn.toupper((text:gsub("ß", "SS")))
end

local function lower(text)
  return vim.fn.tolower((text:gsub("İ", "i̇")))
end

local function toggle(text)
  -- Helix toggles each Unicode scalar independently, including cased
  -- combining marks. Get all byte offsets in one pass through the string.
  local starts = vim.str_utf_pos(text)
  local toggled = {}
  local cache = {}
  for index, first in ipairs(starts) do
    local char = text:sub(first, (starts[index + 1] or #text + 1) - 1)
    if cache[char] == nil then
      local lowered, uppered = lower(char), upper(char)
      if char == lowered then
        cache[char] = uppered
      elseif char == uppered then
        cache[char] = lowered
      else
        cache[char] = char
      end
    end
    toggled[index] = cache[char]
  end
  return table.concat(toggled)
end

local function change_case(text, convert)
  if text:find("\0", 1, true) then
    -- The native case and UTF-8 helpers expect a NUL-free string. Leave
    -- the control bytes between converted spans in place.
    return (text:gsub("[^%z]+", convert))
  end
  return convert(text)
end

function M.upper(text)
  return change_case(text, upper)
end

function M.lower(text)
  return change_case(text, lower)
end

function M.toggle(text)
  return change_case(text, toggle)
end

function M.new(state, history)
  return function(kind)
    local preview = state.preview_selection()
    local selection = preview or state.current_selection()
    local edit = transaction.transform_selection(selection, M[kind])
    if not edit then
      state.exit_extend_mode()
      return
    end

    local scope = history.undo_scope(selection)
    local updated = edit:apply().selection
    local primary = updated:primary()
    if preview then
      state.set_preview_selection(updated, { sync_history = false })
    elseif not position.cells_equal(primary:start_cell(), primary:end_cell()) then
      state.set_preview_selection(updated:select_cursor_cells(), { sync_history = false })
    else
      state_module.move_cursor_to_pos(primary:cursor())
    end
    state.exit_extend_mode()
    scope.commit_now()
  end
end

return M
