local position = require("axelcool1234.helix.position")
local range = require("axelcool1234.helix.range")
local repeat_module = require("axelcool1234.helix.repeat_motion")

local M = {}
local Rows = {}
Rows.__index = Rows
local block_size = 128

-- One scan per command. Fetch only the blocks the selections reach, and
-- remember each visited run's edge so later heads do not rescan it.
function M.scan(buffer)
  return setmetatable({
    buffer = buffer,
    last = position.line_count(buffer),
    blocks = {},
    starts = {},
    ends = {},
  }, Rows)
end

function Rows:line(row)
  if row < 1 or row > self.last then
    return ""
  end
  local block = math.floor((row - 1) / block_size) * block_size
  local lines = self.blocks[block]
  if not lines then
    lines = vim.api.nvim_buf_get_lines(self.buffer, block, math.min(block + block_size, self.last), true)
    self.blocks[block] = lines
  end
  return lines[row - block]
end

function Rows:blank(row)
  -- Preserve whitespace-only separators, including ASCII form feed and
  -- vertical tab, which nextnonblank() and prevnonblank() treat as text.
  return self:line(row):find("%S") == nil
end

function Rows:edge(row, step)
  local edges = step == 1 and self.ends or self.starts
  if edges[row] then
    return edges[row]
  end

  local blank = self:blank(row)
  local line = row
  local next_row = line + step
  while next_row >= 1 and next_row <= self.last and self:blank(next_row) == blank do
    line = next_row
    if edges[line] then
      break
    end
    next_row = line + step
  end
  local edge = edges[line] or line
  for visited = row, line, step do
    edges[visited] = edge
  end
  return edge
end

function Rows:end_cell(row)
  return { row, position.grapheme_count(self:line(row)) + 1 }
end

function Rows:textobject_span(row, around, count)
  local first = self:edge(row, -1)
  local last = self:edge(row, 1)
  if self:blank(row) then
    if last < self.last then
      row = last + 1
    elseif first > 1 then
      row = first - 1
    else
      return { first, 1 }, self:end_cell(last)
    end
    first = self:edge(row, -1)
    last = self:edge(row, 1)
  end
  for _ = 2, count do
    if last == self.last then
      break
    end
    local blank_end = self:edge(last + 1, 1)
    if blank_end == self.last then
      break
    end
    last = self:edge(blank_end + 1, 1)
  end
  if around and last < self.last then
    last = self:edge(last + 1, 1)
  end
  return { first, 1 }, self:end_cell(last)
end

function Rows:forward_boundary(entry, cursor, count)
  local row = cursor[1]
  -- At the final newline of a separator, start with the next paragraph.
  local on_separator_end = self:blank(row) and not self:blank(row + 1) and cursor[2] == self:end_cell(row)[2]
  local anchor = on_separator_end and entry.head or position.boundary_before_cell(self.buffer, cursor)
  if on_separator_end then
    row = row + 1
  end
  for _ = 1, count do
    if row > self.last then
      break
    end
    if not self:blank(row) then
      row = self:edge(row, 1) + 1
    end
    if row <= self.last and self:blank(row) then
      row = self:edge(row, 1) + 1
    end
  end
  if row > self.last then
    self.eof = self.eof or position.line_end_boundary(self.buffer, self.last)
    return anchor, self.eof
  end
  return anchor, position.boundary(row, 0)
end

function Rows:backward_boundary(entry, cursor, count)
  local row = cursor[1]
  local starts_paragraph = not self:blank(row) and self:blank(math.max(1, row - 1))
  local anchor = starts_paragraph and cursor[2] == 1 and position.boundary(row, 0) or entry.head
  if starts_paragraph and cursor[2] ~= 1 then
    row = row + 1
  end
  for _ = 1, count do
    if row == 1 then
      break
    end
    if self:blank(row - 1) then
      row = self:edge(row - 1, -1)
    end
    if row > 1 and not self:blank(row - 1) then
      row = self:edge(row - 1, -1)
    end
  end
  return anchor, position.boundary(row, 0)
end

function Rows:motion(entry, direction, count, extend)
  local anchor, head
  if direction == "forward" then
    anchor, head = self:forward_boundary(entry, entry:cursor(), count)
  else
    anchor, head = self:backward_boundary(entry, entry:cursor(), count)
  end
  if extend then
    local cell = entry:anchor_cell()
    local before = position.boundary_before_cell(self.buffer, cell)
    local order = position.compare_boundaries(head, before)
    anchor = (order < 0 or order == 0 and entry:direction() < 0)
      and position.boundary_after_cell(self.buffer, cell) or before
  end
  if position.boundaries_equal(anchor, head) then
    local cell = position.cell_after_boundary(self.buffer, head)
    return range.from_span_cells(self.buffer, cell, cell)
  end
  return range.from_boundaries(self.buffer, anchor, head)
end

function M.new(opts)
  local state = opts.state

  local function jump(direction, count, steps)
    local rows = M.scan(vim.api.nvim_get_current_buf())
    for _ = 1, steps do
      local before = opts.capture()
      local selection = before.selection:transform(function(entry)
        return rows:motion(entry, direction, count, before.extend_mode)
      end)
      state.set_preview_selection(selection)
      opts.push_if_moved(before, "paragraph")
    end
  end

  return function(direction)
    local count = vim.v.count1
    opts.repeat_motion.remember_counted(function(steps)
      jump(direction, count, steps)
    end, function(steps)
      jump(repeat_module.opposite(direction), count, steps)
    end)
    jump(direction, count, 1)
  end
end

return M
