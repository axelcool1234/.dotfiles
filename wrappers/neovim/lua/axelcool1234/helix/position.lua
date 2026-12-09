local grapheme = require("axelcool1234.helix.grapheme")

local M = {
  grapheme_count = grapheme.count,
  slice_by_grapheme_range = grapheme.slice,
  suffix_from_grapheme_col = grapheme.suffix,
  grapheme_at = grapheme.at,
  byte_col0_from_grapheme_col = grapheme.byte_col0,
  grapheme_col_from_byte_col0 = grapheme.col_from_byte,
  scan_graphemes_by_byte = grapheme.byte_scan,
  scalar_byte_starts = grapheme.scalar_byte_starts,
  display_width = grapheme.display_width,
}

-- Logical points in the Helix layer are gaps between text elements. A
-- boundary is 1-indexed by row and 0-indexed by grapheme column. Unlike a
-- Neovim cursor position it never contains a byte column, and unlike the
-- legacy cell position it does not need a synthetic newline cell.
function M.boundary(row, col0)
  return { row = row, col = col0 }
end

function M.copy_boundary(point)
  return M.boundary(point.row, point.col)
end

function M.compare_boundaries(left, right)
  if left.row ~= right.row then
    return left.row < right.row and -1 or 1
  end
  if left.col ~= right.col then
    return left.col < right.col and -1 or 1
  end
  return 0
end

function M.boundaries_equal(left, right)
  return M.compare_boundaries(left, right) == 0
end

function M.compare_cells(left, right)
  if left[1] ~= right[1] then
    return left[1] < right[1] and -1 or 1
  end
  if left[2] ~= right[2] then
    return left[2] < right[2] and -1 or 1
  end
  return 0
end

function M.cells_equal(left, right)
  return M.compare_cells(left, right) == 0
end

function M.display_col_from_grapheme_col(text, col)
  return M.display_width(text, col - 1) + 1
end

function M.grapheme_col_from_display_col(text, display_col)
  local target = math.max(display_col, 1)
  -- Find the first cell containing the target. A zero-width cell whose
  -- start equals the target still wins over a later cell at that column.
  local low, high = 1, M.grapheme_count(text) + 1
  while low < high do
    local col = math.floor((low + high) / 2)
    local next_display_col = M.display_col_from_grapheme_col(text, col + 1)
    if target < next_display_col
      or (target == next_display_col and target == M.display_col_from_grapheme_col(text, col))
    then
      high = col
    else
      low = col + 1
    end
  end
  return low
end

function M.display_col(buffer, pos)
  local clamped = M.clamp_pos(buffer, pos)
  return M.display_col_from_grapheme_col(M.line_text(buffer, clamped[1]), clamped[2])
end

local function cell_at_display_col(buffer, row, text, display_col)
  local target = math.max(display_col, 1)
  if #text >= 128 and target % 1 == 0 and target < vim.v.maxcol
    and (buffer == 0 or buffer == vim.api.nvim_get_current_buf())
    and not (vim.wo.wrap and (vim.wo.linebreak or vim.wo.breakindent or vim.o.showbreak ~= ""))
  then
    local byte = vim.fn.virtcol2col(0, row, target)
    if byte > 0 then
      local cell = M.grapheme_col_from_byte_col0(text, byte - 1)
      -- Screen columns can include inline decorations and clamp at EOL.
      -- Accept the hint only when the text's own widths prove it covers the target.
      local first = M.display_col_from_grapheme_col(text, cell)
      local after = M.display_col_from_grapheme_col(text, cell + 1)
      -- At an exact boundary, an earlier zero-width cell can win the lookup.
      if target >= first and (target < after or target == first and first == after)
        and (cell == 1 or target ~= first or M.display_col_from_grapheme_col(text, cell - 1) < first)
      then
        return cell, first
      end
    end
  end
  return M.grapheme_col_from_display_col(text, target)
end

function M.grapheme_col_at_display_col(buffer, row, display_col, text)
  local cell = cell_at_display_col(buffer, row, text or M.line_text(buffer, row), display_col)
  return cell
end

function M.exact_grapheme_col_at_display_col(buffer, row, text, display_col)
  local cell, first = cell_at_display_col(buffer, row, text, display_col)
  if (first or M.display_col_from_grapheme_col(text, cell)) == display_col then
    return cell
  end
end

function M.line_count(buffer)
  return vim.api.nvim_buf_line_count(buffer)
end

function M.line_text(buffer, row)
  return vim.api.nvim_buf_get_lines(buffer, row - 1, row, false)[1] or ""
end

function M.line_graphemes(buffer, row)
  return grapheme.reader(M.line_text(buffer, row))
end

function M.has_final_newline(buffer)
  if not vim.bo[buffer].endofline then
    return false
  end
  if M.line_count(buffer) > 1 or M.line_text(buffer, 1) ~= "" then
    return true
  end
  -- Neovim exposes one empty line for both a zero-byte file and a file
  -- containing only LF. The latter has a first byte in the buffer.
  return vim.api.nvim_buf_call(buffer, function()
    return vim.fn.byte2line(1) == 1
  end)
end

function M.logical_line_count(buffer)
  return M.line_count(buffer) + (M.has_final_newline(buffer) and 1 or 0)
end

function M.line_end_boundary(buffer, row)
  local last = M.line_count(buffer)
  if row < last then
    return M.boundary(row + 1, 0)
  end
  if M.has_final_newline(buffer) then
    return M.boundary(last + 1, 0)
  end
  return M.boundary(last, M.grapheme_count(M.line_text(buffer, last)))
end

function M.text_end_column(buffer, row)
  return math.max(M.grapheme_count(M.line_text(buffer, row)), 1)
end

function M.cursor_max_column(buffer, row)
  return M.grapheme_count(M.line_text(buffer, row)) + 1
end

local function clamp_cell(buffer, pos, last)
  if pos[1] > last and M.has_final_newline(buffer) then
    return last + 1, 1, 1
  end
  local row = math.max(1, math.min(pos[1], last))
  local max_col = M.cursor_max_column(buffer, row)
  return row, math.max(1, math.min(pos[2], max_col)), max_col
end

function M.clamp_pos(buffer, pos)
  local row, col = clamp_cell(buffer, pos, M.line_count(buffer))
  return { row, col }
end

function M.clamp_boundary(buffer, point)
  local last = M.line_count(buffer)
  if point.row > last then
    if M.has_final_newline(buffer) then
      return M.boundary(last + 1, 0)
    end
    return M.boundary(last, M.grapheme_count(M.line_text(buffer, last)))
  end
  local row = math.max(1, point.row)
  local col = point.col > 0 and math.min(point.col, M.grapheme_count(M.line_text(buffer, row))) or 0
  return M.boundary(row, col)
end

function M.boundary_before_cell(buffer, pos)
  local clamped = M.clamp_pos(buffer, pos)
  return M.boundary(clamped[1], clamped[2] - 1)
end

function M.boundary_after_cell(buffer, pos)
  local clamped = M.clamp_pos(buffer, pos)
  if M.is_newline_pos(buffer, clamped) then
    return M.boundary(clamped[1] + 1, 0)
  end

  local line = M.line_text(buffer, clamped[1])
  return M.boundary(clamped[1], math.min(clamped[2], M.grapheme_count(line)))
end

function M.cell_after_boundary(buffer, point)
  local clamped = M.clamp_boundary(buffer, point)
  return { clamped.row, clamped.col + 1 }
end

function M.cell_before_boundary(buffer, point)
  local clamped = M.clamp_boundary(buffer, point)
  if clamped.col > 0 then
    return { clamped.row, clamped.col }
  end
  if clamped.row > 1 then
    return { clamped.row - 1, M.cursor_max_column(buffer, clamped.row - 1) }
  end
  return { 1, 1 }
end

local function boundary_to_byte(buffer, point, extmark)
  local last = M.line_count(buffer)
  if point.row > last then
    if extmark and M.has_final_newline(buffer) then
      return last, 0
    end
    return last - 1, #M.line_text(buffer, last)
  end
  local row = math.max(1, point.row)
  if point.col <= 0 then
    return row - 1, 0
  end
  return row - 1, M.byte_col0_from_grapheme_col(M.line_text(buffer, row), point.col + 1)
end

function M.boundary_to_byte(buffer, point)
  return boundary_to_byte(buffer, point, false)
end

-- Extmarks can track the logical boundary after the final LF as a row
-- beyond the buffer. Text APIs and the window cursor use physical positions.
function M.boundary_to_extmark(buffer, point)
  return boundary_to_byte(buffer, point, true)
end

function M.boundary_from_byte(buffer, row0, byte_col0)
  local line_count = M.line_count(buffer)
  if row0 >= line_count then
    if M.has_final_newline(buffer) then
      return M.boundary(line_count + 1, 0)
    end
    local last_line = M.line_text(buffer, line_count)
    return M.boundary(line_count, M.grapheme_count(last_line))
  end

  local row = math.max(1, row0 + 1)
  local line = M.line_text(buffer, row)
  return M.boundary(row, M.grapheme_col_from_byte_col0(line, byte_col0) - 1)
end

function M.is_newline_pos(buffer, pos)
  local last = M.line_count(buffer)
  local row, col, max_col = clamp_cell(buffer, pos, last)
  return col == max_col and (row < last or (row == last and M.has_final_newline(buffer)))
end

function M.cell_text(buffer, pos)
  if M.is_newline_pos(buffer, pos) then
    return "\n"
  end
  return M.grapheme_at(M.line_text(buffer, pos[1]), pos[2])
end

function M.byte_before_cell(buffer, pos)
  return M.boundary_to_byte(buffer, M.boundary_before_cell(buffer, pos))
end

function M.byte_after_cell(buffer, pos)
  return M.boundary_to_byte(buffer, M.boundary_after_cell(buffer, pos))
end

function M.offset_cell(buffer, pos, offset)
  local last = M.line_count(buffer)
  local row, col, max_col = clamp_cell(buffer, pos, last)
  if offset < 0 then
    while row > 1 and offset < 1 - col do
      offset = offset + col
      row = row - 1
      col = M.cursor_max_column(buffer, row)
    end
    return { row, math.max(1, col + offset) }
  end

  while offset > max_col - col do
    if row >= last then
      if row == last and M.has_final_newline(buffer) then
        return { last + 1, 1 }
      end
      return { row, max_col }
    end
    -- The step from a newline cell to the next line start costs one.
    offset = offset - (max_col - col + 1)
    row = row + 1
    col = 1
    max_col = M.cursor_max_column(buffer, row)
  end
  return { row, col + offset }
end

function M.next_pos(buffer, pos)
  return M.offset_cell(buffer, pos, 1)
end

function M.prev_pos(buffer, pos)
  return M.offset_cell(buffer, pos, -1)
end

return M
