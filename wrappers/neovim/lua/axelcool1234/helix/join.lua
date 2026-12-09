local comments = require("axelcool1234.helix.comments")
local position = require("axelcool1234.helix.position")
local selections = require("axelcool1234.helix.selection")
local transaction = require("axelcool1234.helix.transaction")

local M = {}

local function track_joined_selection(edit, selection, lines, starts, ends)
  for _, entry in ipairs(selection.ranges) do
    local from, to = entry:from(), entry:to()
    -- Through a replacement, Helix keeps the left and right edges on
    -- their respective sides. Interior starts follow the separator and
    -- interior ends precede it. Choose extmark gravity for each endpoint.
    local before = starts[from.row] and position.grapheme_count(lines[from.row]) == from.col
    local trimmed = ends[to.row]
    local after = (trimmed and position.grapheme_col_from_byte_col0(lines[to.row], trimmed) - 1 == to.col)
      or (entry:is_empty() and not before)
    local affinity = before and (after and "outside" or "before") or (after and "after" or "inside")
    edit:track_range(entry, { affinity = affinity, expand_collapsed = true })
  end
end

local function plan(selection, select_spaces)
  local buffer = selection.buffer
  local physical_end = position.line_count(buffer)
  local logical_end = position.logical_line_count(buffer)
  local tokens = comments.line_tokens(buffer)
  local lines, removals = {}, {}

  for _, entry in ipairs(selection.ranges) do
    local first, last = entry:line_span()
    if first == last then
      last = math.min(last + 1, logical_end)
    end
    if first < last then
      -- Selections can share a row or request the same break. Read each
      -- covered row once and fetch contiguous spans through the line API.
      local start = first
      while start <= last and lines[start] do
        start = start + 1
      end
      local stop = math.min(last, physical_end)
      if start <= stop then
        for index, text in ipairs(vim.api.nvim_buf_get_lines(buffer, start - 1, stop, false)) do
          lines[start + index - 1] = text
        end
      end

      local current_token = comments.match_line_token(lines[first]:gsub("^[ \t]*", ""), tokens)
      for row = first, last - 1 do
        local right = lines[row + 1] or ""
        local indent = #right:match("^[ \t]*")
        local token = comments.match_line_token(right:sub(indent + 1), tokens)
        local remove = indent
        if token and token == current_token then
          local leader_end = indent + #token
          remove = leader_end + #right:sub(leader_end + 1):match("^[ \t]*")
        elseif token then
          current_token = token
        end
        removals[row] = math.max(removals[row] or 0, remove)
      end
    end
  end
  if not next(removals) then
    return
  end

  local edit = transaction.new(buffer)
  local rows = vim.tbl_keys(removals)
  table.sort(rows)
  local starts, ends = {}, {}
  local has_spaces = false
  local first
  for index, row in ipairs(rows) do
    first = first or row
    local remove = removals[row]
    local right = lines[row + 1] or ""
    local inserts_space = remove < #right
    -- A fully consumed row shares an endpoint with the next join.
    -- Coalesce these changes while leaving all retained text in place.
    if inserts_space or rows[index + 1] ~= row + 1 then
      local left = lines[first]
      if inserts_space then
        if select_spaces then
          edit:track_insertion(position.boundary(first, position.grapheme_count(left)))
          has_spaces = true
        else
          starts[first] = true
          ends[row + 1] = remove
        end
      end
      edit:replace_bytes(first - 1, #left, row, remove, inserts_space and " " or "")
      first = nil
    end
  end
  if not has_spaces then
    track_joined_selection(edit, selection, lines, starts, ends)
  end
  return edit, has_spaces and 1 or selection.primary_index
end

function M.new(state, history)
  return function(select_spaces)
    local selection = state.current_selection()
    local edit, primary = plan(selection, select_spaces)
    if not edit then
      return
    end

    local change = history.undo_scope(selection)
    local updated = edit:apply()
    local result = selections.new(selection.buffer, updated.ranges, primary)
    state.set_preview_selection(result, { sync_history = false })
    change.commit_now()
  end
end

return M
