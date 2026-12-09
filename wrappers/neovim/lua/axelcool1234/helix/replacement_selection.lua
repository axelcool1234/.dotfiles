local position = require("axelcool1234.helix.position")
local range_module = require("axelcool1234.helix.range")

local M = {}
local upper_bound = { bound = "upper" }

local function eligible(edit)
  return edit.selection_index
    and not edit.range:is_empty()
    and not edit.range.visual_anchor
    and not edit.range.visual_cursor
end

local function group_for(buffer, edits, first, last, newline_width)
  local initial = edits[first]
  local members, replacements = {}, {}
  local old_length, source_row, source_line = 0
  for index = first, last do
    local edit = edits[index]
    local text
    if edit.start_row == edit.end_row then
      if source_row ~= edit.start_row then
        source_row = edit.start_row
        source_line = position.line_text(buffer, source_row + 1)
      end
      text = source_line:sub(edit.start_col + 1, edit.end_col)
    else
      text = edit.range:text()
    end
    members[#members + 1] = { range = edit.range, start = old_length }
    -- Range:text() uses LF for each logical newline. Helix's scalar
    -- positions also count the CR in a CRLF buffer.
    old_length = old_length + vim.str_utfindex(text, "utf-32") + (edit.end_row - edit.start_row) * (newline_width - 1)
    replacements[#replacements + 1] = edit.replacement
  end

  local lines = vim.split(table.concat(replacements), "\n", { plain = true })
  local row_starts, byte_starts = {}, {}
  local length = 0
  for index, line in ipairs(lines) do
    row_starts[index] = length
    local bytes = position.scalar_byte_starts(line)
    length = length + #bytes + (index < #lines and newline_width or 0)
    bytes[#bytes + 1] = #line + 1
    byte_starts[index] = bytes
  end
  return {
    first = initial.selection_index,
    members = members,
    same_length = length == old_length,
    row_starts = row_starts,
    byte_starts = byte_starts,
    length = length,
  }
end

function M.groups(buffer, edits)
  local groups = {}
  local newline_width
  local first = 1
  while first < #edits do
    local last = first
    local supported = eligible(edits[first])
    while last < #edits do
      local left, right = edits[last], edits[last + 1]
      if not left.selection_index
        or right.selection_index ~= left.selection_index + 1
        or left.end_row ~= right.start_row
        or left.end_col ~= right.start_col
      then
        break
      end
      supported = supported and eligible(right)
      last = last + 1
    end
    -- A run maps as one change. Keep the general tracker for the whole
    -- run when it includes a point or a separate visual endpoint.
    if supported and last > first then
      newline_width = newline_width or (vim.bo[buffer].fileformat == "dos" and 2 or 1)
      local group = group_for(buffer, edits, first, last, newline_width)
      for index = first, last do
        groups[edits[index].selection_index] = group
      end
    end
    first = last + 1
  end
  return groups
end

local function mapped_scalars(group, index)
  -- Helix treats touching replacements as one change. Interior starts
  -- keep their scalar index for equal-size changes and otherwise follow
  -- the new span. Interior ends precede the span.
  local from = index == 1 and 0 or group.length
  if group.same_length then
    from = group.members[index].start
  end
  local to = index == #group.members and group.length or 0
  return from, to
end

local function replacement_point(group, row0, col0, scalar, round_up)
  local index = #group.row_starts == 1 and 1 or vim.list.bisect(group.row_starts, scalar, upper_bound) - 1
  local bytes = group.byte_starts[index]
  local scalar_col = scalar - group.row_starts[index] + 1
  local row = row0 + index - 1
  -- A scalar offset between CR and LF lies within a single newline cell.
  if scalar_col > #bytes and round_up then
    return row + 1, 0
  end
  local prefix = index == 1 and col0 or 0
  return row, prefix + bytes[math.min(scalar_col, #bytes)] - 1
end

function M.resolve(buffer, group, row0, col0, ranges)
  local last_row = position.line_count(buffer)
  local lines = {}
  local function boundary_at(scalar, round_up)
    local row, byte = replacement_point(group, row0, col0, scalar, round_up)
    if row >= last_row then
      return position.boundary_from_byte(buffer, row, byte)
    end
    local line = lines[row]
    if line == nil then
      line = position.line_text(buffer, row + 1)
      lines[row] = line
    end
    local col = position.grapheme_col_from_byte_col0(line, byte)
    if round_up and position.byte_col0_from_grapheme_col(line, col) < byte then
      col = col + 1
    end
    return position.boundary(row + 1, col - 1)
  end

  for index, member in ipairs(group.members) do
    local start, finish = mapped_scalars(group, index)
    local backward = (member.range:direction() < 0) ~= (start > finish)
    local from = boundary_at(math.min(start, finish), false)
    local to
    if start == finish then
      to = position.boundary_after_cell(buffer, position.cell_after_boundary(buffer, from))
      backward = false
    else
      to = boundary_at(math.max(start, finish), true)
    end
    if backward then
      from, to = to, from
    end
    ranges[group.first + index - 1] = range_module.from_boundaries(buffer, from, to, {
      goal_display_col = member.range.goal_display_col,
      kind = member.range.kind,
    })
  end
end

return M
