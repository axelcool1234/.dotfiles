local position = require("axelcool1234.helix.position")
local range = require("axelcool1234.helix.range")
local selection = require("axelcool1234.helix.selection")

local M = {}

local function display_lookup(buffer, exact)
  local rows, rows_by_text = {}, {}

  local function line(row)
    if not rows[row] then
      local text = position.line_text(buffer, row)
      if not rows_by_text[text] then
        rows_by_text[text] = { text = text, columns = {} }
      end
      rows[row] = rows_by_text[text]
    end
    return rows[row]
  end

  local function display_at(cell)
    local source_row = line(cell[1])
    source_row.display_cols = source_row.display_cols or {}
    local column = source_row.display_cols[cell[2]]
    if not column then
      column = position.display_col_from_grapheme_col(source_row.text, cell[2])
      source_row.display_cols[cell[2]] = column
    end
    return column
  end

  local function column_at(row, display_col)
    local target = line(row)
    local column = target.columns[display_col]
    if column == nil then
      if exact then
        target.width = target.width or position.display_width(target.text) + 1
        column = display_col <= target.width
          and position.exact_grapheme_col_at_display_col(buffer, row, target.text, display_col) or false
      else
        column = position.grapheme_col_at_display_col(buffer, row, display_col, target.text)
      end
      target.columns[display_col] = column
    end
    return column
  end
  return display_at, column_at
end

function M.move(source, offset, extend)
  local buffer = source.buffer
  local last = position.line_count(buffer)
  local display_at, column_at = display_lookup(buffer, false)
  local ranges = {}
  for index, entry in ipairs(source.ranges) do
    local cursor = entry:cursor()
    local preferred = entry.goal_display_col or display_at(position.clamp_pos(buffer, cursor))
    local row = math.max(1, math.min(cursor[1] + offset, last))
    local target = { row, column_at(row, preferred) }
    local moved = extend and range.from_span_cells(buffer, entry:anchor_cell(), target)
      or range.cursor_cell(buffer, target)
    moved.goal_display_col = preferred
    ranges[index] = moved
  end
  return ranges
end

function M.copy(source, delta, count)
  local buffer = source.buffer
  local last_row = position.logical_line_count(buffer)
  local ranges = vim.list_slice(source.ranges)
  local original_primary = source:primary()
  local primary = original_primary
  local reset_goal = false
  local display_at, column_at = display_lookup(buffer, true)

  for index, entry in ipairs(source.ranges) do
    local is_primary = entry == original_primary
    if entry.goal_display_col then
      local original = entry:copy()
      original.goal_display_col = nil
      ranges[index] = original
      reset_goal = true
      if is_primary then
        primary = original
      end
    end
    local anchor, cursor = entry:anchor_cell(), entry:cursor()
    local is_point = position.cells_equal(anchor, cursor)
    local anchor_display = display_at(anchor)
    local cursor_display = is_point and anchor_display or display_at(cursor)
    local step = (math.abs(cursor[1] - anchor[1]) + 1) * delta
    local offset = step
    local created = 0
    while created < count do
      local anchor_row = math.max(1, anchor[1] + offset)
      local cursor_row = math.max(1, cursor[1] + offset)
      if anchor_row > last_row or cursor_row > last_row then
        break
      end
      if anchor_row == anchor[1] and cursor_row == cursor[1] then
        break
      end

      local anchor_col = column_at(anchor_row, anchor_display)
      local cursor_col = is_point and anchor_col or column_at(cursor_row, cursor_display)
      if anchor_col and cursor_col then
        local target = { cursor_row, cursor_col }
        local clone = is_point and range.cursor_cell(buffer, target)
          or range.from_span_cells(buffer, { anchor_row, anchor_col }, target)
        ranges[#ranges + 1] = clone
        if is_primary then
          primary = clone
        end
        created = created + 1
      end
      if anchor_row == 1 and cursor_row == 1 then
        break
      end
      offset = offset + step
    end
  end

  if reset_goal or #ranges > #source.ranges then
    return selection.new(buffer, ranges, source.primary_index, primary)
  end
end

function M.split(source)
  local buffer = source.buffer
  local ranges = {}
  for _, entry in ipairs(source.ranges) do
    if entry:is_empty() then
      ranges[#ranges + 1] = entry
    else
      local first, last = entry:from(), entry:to()
      local final_row = last.col == 0 and last.row - 1 or last.row
      for row = first.row, final_row do
        local start_col = row == first.row and first.col or 0
        local end_col = row == last.row and last.col or position.grapheme_count(position.line_text(buffer, row))
        if start_col == end_col then
          -- Helix gives an empty piece the newline cell to maintain a block cursor.
          local newline = { row, start_col + 1 }
          ranges[#ranges + 1] = range.from_span_cells(buffer, newline, newline)
        else
          ranges[#ranges + 1] = range.from_boundaries(buffer, position.boundary(row, start_col), position.boundary(row, end_col))
        end
      end
    end
  end
  return selection.new(buffer, ranges)
end

function M.extend(source, count)
  local buffer = source.buffer
  local last_row = position.logical_line_count(buffer)
  local backward = source:primary():direction() < 0
  return source:transform(function(entry)
    local first, last = entry:line_span()
    local full_start = entry:from().col == 0
    local full_end = position.boundaries_equal(entry:to(), position.line_end_boundary(buffer, last))
    local extra = full_start and full_end and count or count - 1
    if backward then
      return range.full_lines(buffer, math.max(first - extra, 1), last, true)
    end
    return range.full_lines(buffer, first, math.min(last + extra, last_row))
  end)
end

function M.extend_to_bounds(source)
  local ranges = {}
  local group
  local primary

  local function append()
    ranges[#ranges + 1] = range.full_lines(source.buffer, group.first, group.last, group.backward)
  end

  -- Multiple selections on a row expand onto the same line span. Combine
  -- overlapping spans before constructing a full-line range for each group.
  for index, entry in ipairs(source.ranges) do
    local first, last = entry:line_span()
    local backward = entry:direction() < 0
    if group and first <= group.last then
      group.last = math.max(group.last, last)
      group.backward = group.backward and backward
    else
      if group then
        append()
      end
      group = { first = first, last = last, backward = backward }
    end
    if index == source.primary_index then
      primary = #ranges + 1
    end
  end
  append()
  return selection.new(source.buffer, ranges, primary)
end

function M.shrink_to_bounds(source)
  local buffer = source.buffer
  return source:transform(function(entry)
    local first, last = entry:line_span()
    if first == last then
      return entry
    end
    if entry:from().col > 0 then
      first = first + 1
    end
    if not position.boundaries_equal(entry:to(), position.line_end_boundary(buffer, last)) then
      last = last - 1
    end
    if first > last then
      return range.cursor_cell(buffer, { first, 1 })
    end
    return range.full_lines(buffer, first, last, entry:direction() < 0)
  end)
end

return M
