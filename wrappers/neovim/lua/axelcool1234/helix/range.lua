local position = require("axelcool1234.helix.position")
local trim = require("axelcool1234.helix.trim")

local M = {}
local Range = {}

local function copy_cell(cell)
  return { cell[1], cell[2] }
end

local function buffer_for(range)
  local buffer = range._buffer
  if buffer and vim.api.nvim_buf_is_valid(buffer) then
    return buffer
  end
  return vim.api.nvim_get_current_buf()
end

local function direction(range)
  if range.kind == "cursor" then
    return 0
  end
  return -position.compare_boundaries(range.anchor, range.head)
end

function Range:copy()
  return M.copy(buffer_for(self), self)
end

function Range:direction()
  return direction(self)
end

function Range:is_empty()
  return position.boundaries_equal(self.anchor, self.head)
end

function Range:has_same_positions(other)
  if self.goal_display_col ~= other.goal_display_col then
    return false
  end
  if self == other or (self._buffer == other._buffer and self.kind == other.kind
    and not (self.visual_anchor or other.visual_anchor or self.visual_cursor or other.visual_cursor)
    and position.boundaries_equal(self.anchor, other.anchor)
    and position.boundaries_equal(self.head, other.head))
  then
    return true
  end

  -- Different boundaries or visual endpoints can still project to the same cells.
  return self:is_empty() == other:is_empty()
    and position.cells_equal(self:anchor_cell(), other:anchor_cell())
    and position.cells_equal(self:cursor(), other:cursor())
end

local function ordered_bounds(range)
  if position.compare_boundaries(range.anchor, range.head) <= 0 then
    return range.anchor, range.head
  end
  return range.head, range.anchor
end

function Range:from()
  local from = ordered_bounds(self)
  return position.copy_boundary(from)
end

function Range:to()
  local _, to = ordered_bounds(self)
  return position.copy_boundary(to)
end

function Range:cursor()
  local buffer = buffer_for(self)
  if self.visual_cursor then
    return copy_cell(self.visual_cursor)
  end
  if self:is_empty() then
    return position.cell_after_boundary(buffer, self.head)
  end
  if direction(self) < 0 then
    return position.cell_after_boundary(buffer, self.head)
  end
  return position.cell_before_boundary(buffer, self.head)
end

function Range:cursor_row()
  if self.visual_cursor then
    return self.visual_cursor[1]
  end
  if self.head.col == 0 and self.head.row > 1 and not self:is_empty() and direction(self) >= 0 then
    return self.head.row - 1
  end
  return self.head.row
end

function Range:anchor_cell()
  local buffer = buffer_for(self)
  if self.visual_anchor then
    return copy_cell(self.visual_anchor)
  end
  if self:is_empty() then
    return self:cursor()
  end
  if direction(self) < 0 then
    return position.cell_before_boundary(buffer, self.anchor)
  end
  return position.cell_after_boundary(buffer, self.anchor)
end

function Range:reversed()
  return M.from_boundaries(buffer_for(self), self.head, self.anchor, {
    kind = self.kind,
    goal_display_col = self.goal_display_col,
    visual_cursor = self.visual_anchor,
    visual_anchor = self.visual_cursor,
  })
end

function Range:start_cell()
  return position.cell_after_boundary(buffer_for(self), self:from())
end

function Range:end_cell()
  if self:is_empty() then
    return self:start_cell()
  end
  return position.cell_before_boundary(buffer_for(self), self:to())
end

function Range:line_span()
  local from, to = ordered_bounds(self)
  local last = to.row
  if to.col == 0 and last > from.row then
    last = last - 1
  end
  return from.row, last
end

-- A user-facing block cursor covers one grapheme or newline. At EOF there is
-- no cell to cover, so the cursor is represented by an empty range.
function Range:is_cursor()
  return self.kind == "cursor"
end

function Range:as_selection()
  if self.kind ~= "cursor" then
    return self:copy()
  end
  return M.from_boundaries(buffer_for(self), self.anchor, self.head, {
    kind = "selection",
    goal_display_col = self.goal_display_col,
    visual_cursor = self.visual_cursor,
    visual_anchor = self.visual_anchor,
  })
end

function Range:byte_range()
  local buffer = buffer_for(self)
  local from, to = ordered_bounds(self)
  local start_row, start_col = position.boundary_to_byte(buffer, from)
  local end_row, end_col = position.boundary_to_byte(buffer, to)
  return start_row, start_col, end_row, end_col
end

function Range:grapheme_count()
  local from, to = ordered_bounds(self)
  local count = to.col - from.col
  if from.row < to.row then
    -- Each full row before the end contributes its logical newline as well.
    local lines = vim.api.nvim_buf_get_lines(buffer_for(self), from.row - 1, to.row - 1, false)
    for _, line in ipairs(lines) do
      count = count + position.grapheme_count(line) + 1
    end
  end
  return count
end

function Range:text()
  local buffer = buffer_for(self)
  local start_row, start_col, end_row, end_col = self:byte_range()
  local pieces = vim.api.nvim_buf_get_text(buffer, start_row, start_col, end_row, end_col, {})
  local text = table.concat(pieces, "\n")
  if self:to().row > position.line_count(buffer) and not self:is_empty() then
    text = text .. "\n"
  end
  return text
end

function Range:trim()
  if self:is_empty() then
    return
  end

  local buffer = buffer_for(self)
  local from, to = ordered_bounds(self)
  local first, last = trim.bounds(buffer, from, to)
  if not first then
    return
  end
  if self:direction() < 0 then
    first, last = last, first
  end
  return M.from_boundaries(buffer, first, last)
end

function Range:overlaps(other)
  local left_from, left_to = ordered_bounds(self)
  local right_from, right_to = ordered_bounds(other)
  if self:is_empty() or other:is_empty() then
    return position.boundaries_equal(left_from, right_from)
  end
  return position.compare_boundaries(left_from, right_to) < 0 and position.compare_boundaries(right_from, left_to) < 0
end

function Range:merge(other, prefer_self)
  local left_from, left_to = ordered_bounds(self)
  local right_from, right_to = ordered_bounds(other)
  local from = position.compare_boundaries(left_from, right_from) <= 0 and left_from or right_from
  local to = position.compare_boundaries(left_to, right_to) >= 0 and left_to or right_to
  local source = prefer_self and self or other
  local backward = self:direction() < 0 and other:direction() < 0
  local merged = backward and M.from_boundaries(buffer_for(self), to, from) or M.from_boundaries(buffer_for(self), from, to)
  merged.kind = self.kind == "cursor" and other.kind == "cursor" and "cursor" or "selection"
  merged.goal_display_col = source.goal_display_col
  if source.visual_cursor and (backward or source:direction() >= 0) then
    merged.visual_cursor = copy_cell(source.visual_cursor)
  end
  return merged
end

local metatable = { __index = Range }

function M.is_range(value)
  return getmetatable(value) == metatable
end

function M.starts_before(left, right)
  local left_from, left_to = ordered_bounds(left)
  local right_from, right_to = ordered_bounds(right)
  local comparison = position.compare_boundaries(left_from, right_from)
  if comparison ~= 0 then
    return comparison < 0
  end
  return position.compare_boundaries(left_to, right_to) < 0
end

function M.from_boundaries(buffer, anchor, head, opts)
  opts = opts or {}
  local clamped_anchor = position.clamp_boundary(buffer, anchor)
  local range = {
    _buffer = buffer,
    anchor = clamped_anchor,
    head = anchor == head and position.copy_boundary(clamped_anchor) or position.clamp_boundary(buffer, head),
    kind = opts.kind or "selection",
    goal_display_col = opts.goal_display_col,
    visual_cursor = opts.visual_cursor and copy_cell(opts.visual_cursor) or nil,
    visual_anchor = opts.visual_anchor and copy_cell(opts.visual_anchor) or nil,
  }
  setmetatable(range, metatable)
  return range
end

-- Construct a directional, half-open span from inclusive anchor/cursor cells.
-- Equal cells deliberately mean a one-cell range. Use M.empty for an
-- insertion point.
function M.from_span_cells(buffer, anchor_cell, cursor_cell, opts)
  opts = opts or {}
  local anchor = position.clamp_pos(buffer, anchor_cell)
  local cursor = position.clamp_pos(buffer, cursor_cell)
  local before = anchor[1] < cursor[1] or (anchor[1] == cursor[1] and anchor[2] < cursor[2])
  local after = anchor[1] > cursor[1] or (anchor[1] == cursor[1] and anchor[2] > cursor[2])

  if after then
    return M.from_boundaries(buffer, position.boundary_after_cell(buffer, anchor), position.boundary_before_cell(buffer, cursor), opts)
  end

  return M.from_boundaries(buffer, position.boundary_before_cell(buffer, anchor), position.boundary_after_cell(buffer, cursor), opts)
end

function M.full_lines(buffer, start_row, end_row, backward)
  local start = position.boundary(start_row, 0)
  local finish = position.line_end_boundary(buffer, end_row)
  if backward then
    return M.from_boundaries(buffer, finish, start)
  end
  return M.from_boundaries(buffer, start, finish)
end

function M.cursor_cell(buffer, cell, opts)
  opts = vim.tbl_extend("force", opts or {}, { kind = "cursor" })
  return M.from_span_cells(buffer, cell, cell, opts)
end

function M.empty(buffer, boundary, opts)
  opts = vim.tbl_extend("force", opts or {}, { kind = "insertion" })
  return M.from_boundaries(buffer, boundary, boundary, opts)
end

function M.from_byte_range(buffer, start_row0, start_col0, end_row0, end_col0, opts)
  local from = position.boundary_from_byte(buffer, start_row0, start_col0)
  local to = start_row0 == end_row0 and start_col0 == end_col0 and from
    or position.boundary_from_byte(buffer, end_row0, end_col0)
  opts = opts or {}
  if opts.backward == true then
    return M.from_boundaries(buffer, to, from, opts)
  end
  return M.from_boundaries(buffer, from, to, opts)
end

function M.copy(buffer, range)
  assert(M.is_range(range), "expected a Range")
  return M.from_boundaries(buffer, range.anchor, range.head, {
    kind = range.kind,
    goal_display_col = range.goal_display_col,
    visual_cursor = range.visual_cursor,
    visual_anchor = range.visual_anchor,
  })
end

function M.line_ranges(entries)
  local ranges = {}
  for _, entry in ipairs(entries) do
    local first, last = entry:line_span()
    ranges[#ranges + 1] = { start_row = first, end_row = last }
  end

  table.sort(ranges, function(left, right)
    if left.start_row == right.start_row then
      return left.end_row < right.end_row
    end

    return left.start_row < right.start_row
  end)

  local merged = {}
  for _, range in ipairs(ranges) do
    local last = merged[#merged]
    if last and range.start_row <= last.end_row + 1 then
      last.end_row = math.max(last.end_row, range.end_row)
    else
      merged[#merged + 1] = { start_row = range.start_row, end_row = range.end_row }
    end
  end

  return merged
end

return M
