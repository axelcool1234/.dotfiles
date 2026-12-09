local position = require("axelcool1234.helix.position")
local range = require("axelcool1234.helix.range")

local M = {}

local function byte_column(line, column)
  return math.max(0, math.min(#line, (tonumber(column) or 1) - 1))
end

function M.range(buffer, item, whole_line)
  if whole_line then
    local row = math.max(1, math.min(tonumber(item.lnum) or 1, position.line_count(buffer)))
    return range.full_lines(buffer, row, row)
  end

  local last = position.logical_line_count(buffer)
  local row = math.max(1, math.min(tonumber(item.lnum) or 1, last))
  local line = position.line_text(buffer, row)
  local first_byte = byte_column(line, item.col)
  local first = position.boundary(row, position.grapheme_col_from_byte_col0(line, first_byte) - 1)
  local end_col = tonumber(item.end_col)
  if end_col and end_col > 0 then
    local end_row = tonumber(item.end_lnum)
    end_row = end_row and end_row > 0 and math.min(end_row, last) or row
    local end_line = end_row == row and line or position.line_text(buffer, end_row)
    local end_byte = byte_column(end_line, end_col)
    if end_row == row and end_byte == first_byte then
      return range.empty(buffer, first)
    end
    if end_row > row or (end_row == row and end_byte > first_byte) then
      -- The last included byte gives the end of its grapheme. An exclusive
      -- end at column one includes the preceding newline, including at EOF.
      local finish_col = end_byte > 0 and position.grapheme_col_from_byte_col0(end_line, end_byte - 1) or 0
      return range.from_boundaries(buffer, position.boundary(end_row, finish_col), first)
    end
  end

  local cell = { row, first.col + 1 }
  return range.from_span_cells(buffer, cell, cell)
end

return M
