local position = require("axelcool1234.helix.position")
local range_module = require("axelcool1234.helix.range")

local M = {}
local Selection = {}
Selection.__index = Selection

function Selection:copy()
  return M.new(self.buffer, self.ranges, self.primary_index)
end

function Selection:primary()
  return self.ranges[self.primary_index]
end

function Selection:len()
  return #self.ranges
end

function Selection:has_same_positions(other)
  if self.buffer ~= other.buffer or self.primary_index ~= other.primary_index or self:len() ~= other:len() then
    return false
  end
  for index, range in ipairs(self.ranges) do
    if not range:has_same_positions(other.ranges[index]) then
      return false
    end
  end
  return true
end

function Selection:into_single()
  return M.single(self.buffer, self:primary())
end

function Selection:select_cursor_cells()
  return self:transform(function(range)
    return range:as_selection()
  end)
end

function Selection:forward()
  for _, range in ipairs(self.ranges) do
    if range:direction() < 0 then
      return self:transform(function(entry)
        return entry:direction() < 0 and entry:reversed() or entry
      end)
    end
  end
  return self
end

function Selection:transform(transform)
  local ranges = {}
  local primary
  for index, range in ipairs(self.ranges) do
    ranges[index] = transform(range:copy(), index)
    assert(range_module.is_range(ranges[index]), "selection transform must return a Range")
    if index == self.primary_index then
      primary = ranges[index]
    end
  end
  return M.new(self.buffer, ranges, self.primary_index, primary)
end

function Selection:transform_iter(transform)
  local ranges = {}
  local primary
  for index, range in ipairs(self.ranges) do
    local produced = transform(range:copy(), index) or {}
    for _, next_range in ipairs(produced) do
      assert(range_module.is_range(next_range), "selection transform_iter must return Ranges")
      ranges[#ranges + 1] = next_range
      if index == self.primary_index and not primary then
        primary = next_range
      end
    end
  end
  assert(#ranges > 0, "a selection transform cannot remove every range")
  return M.new(self.buffer, ranges, 1, primary or ranges[1])
end

function Selection:replace(index, range)
  assert(range_module.is_range(range), "expected a Range")
  local ranges = {}
  for range_index, existing in ipairs(self.ranges) do
    ranges[range_index] = range_index == index and range or existing
  end
  return M.new(self.buffer, ranges, self.primary_index, ranges[self.primary_index])
end

function Selection:push(range, make_primary)
  assert(range_module.is_range(range), "expected a Range")
  local ranges = vim.list_extend({}, self.ranges)
  ranges[#ranges + 1] = range
  local primary = make_primary == true and range or ranges[self.primary_index]
  return M.new(self.buffer, ranges, self.primary_index, primary)
end

function Selection:remove(index)
  assert(#self.ranges > 1, "cannot remove the last range from a selection")
  local ranges = {}
  local primary = self:primary()
  for range_index, range in ipairs(self.ranges) do
    if range_index ~= index then
      ranges[#ranges + 1] = range
    end
  end
  if index == self.primary_index then
    primary = ranges[math.min(index, #ranges)]
  end
  return M.new(self.buffer, ranges, 1, primary)
end

function Selection:filter(predicate)
  local ranges = {}
  local primary
  local previous
  for index, range in ipairs(self.ranges) do
    if predicate(range:copy(), index) then
      ranges[#ranges + 1] = range
      if index == self.primary_index then
        primary = range
      elseif index < self.primary_index then
        previous = range
      end
    end
  end
  if #ranges == 0 then
    return nil
  end
  primary = primary or previous or ranges[1]
  return M.new(self.buffer, ranges, 1, primary)
end

function Selection:texts()
  local texts = {}
  for index, range in ipairs(self.ranges) do
    texts[index] = range:text()
  end
  return texts
end

function Selection:trim()
  local ranges = {}
  local primary
  for index, range in ipairs(self.ranges) do
    local trimmed = range:trim()
    if trimmed then
      ranges[#ranges + 1] = trimmed
      if index == self.primary_index then
        primary = trimmed
      end
    end
  end
  if #ranges > 0 then
    return M.new(self.buffer, ranges, 1, primary or ranges[#ranges])
  end
end

local function span_end(buffer, range)
  if range:is_empty() then
    -- Merging treats an insertion point as its block cursor cell.
    return position.boundary_after_cell(buffer, range:start_cell())
  end
  return range:to()
end

local function merged_span(buffer, first, finish, backward)
  if backward then
    return range_module.from_boundaries(buffer, finish, first)
  end
  return range_module.from_boundaries(buffer, first, finish)
end

function Selection:merge(consecutive)
  local buffer = self.buffer
  local ranges = self.ranges
  if not consecutive then
    return M.single(buffer, merged_span(
      buffer, ranges[1]:from(), span_end(buffer, ranges[#ranges]), self:primary():direction() < 0
    ))
  end

  local entries = {}
  local primary
  local group = ranges[1]
  local first, finish = group:from(), span_end(buffer, group)
  local backward = group:direction() < 0
  local contains_primary = self.primary_index == 1
  local combined = false

  local function append_group()
    local result = combined and merged_span(buffer, first, finish, backward) or group
    entries[#entries + 1] = result
    if contains_primary then
      primary = result
    end
  end

  -- The selection already stores its ranges in document order.
  for index = 2, #ranges do
    local entry = ranges[index]
    local start = entry:from()
    if position.compare_boundaries(start, finish) <= 0 then
      if not contains_primary then
        backward = entry:direction() < 0
      end
      contains_primary = contains_primary or index == self.primary_index
      finish = span_end(buffer, entry)
      combined = true
    else
      append_group()
      group = entry
      first, finish = start, span_end(buffer, entry)
      backward = entry:direction() < 0
      contains_primary = index == self.primary_index
      combined = false
    end
  end
  append_group()
  return M.new(buffer, entries, 1, primary)
end

function Selection:normalize(primary_range)
  if #self.ranges == 0 then
    return self
  end

  primary_range = primary_range or self.ranges[self.primary_index]
  table.sort(self.ranges, range_module.starts_before)
  local normalized = {}
  local normalized_primary = 1

  for _, range in ipairs(self.ranges) do
    local previous = normalized[#normalized]
    if previous and previous:overlaps(range) then
      local keep_previous = previous == primary_range
      normalized[#normalized] = previous:merge(range, keep_previous)
      if previous == primary_range or range == primary_range then
        primary_range = normalized[#normalized]
        normalized_primary = #normalized
      end
    else
      normalized[#normalized + 1] = range
      if range == primary_range then
        normalized_primary = #normalized
      end
    end
  end

  self.ranges = normalized
  self.primary_index = normalized_primary
  return self
end

function M.new(buffer, ranges, primary_index, primary_range)
  assert(#ranges > 0, "a selection must contain at least one range")
  local copied = {}
  local original_primary = primary_range or ranges[primary_index or 1]
  local primary
  for index, range in ipairs(ranges) do
    copied[index] = range_module.copy(buffer, range)
    if range == original_primary then
      primary = copied[index]
    end
  end
  local selection = setmetatable({
    buffer = buffer,
    ranges = copied,
    primary_index = primary_index or 1,
  }, Selection)
  return selection:normalize(primary)
end

function M.single(buffer, range)
  return M.new(buffer, { range }, 1)
end

return M
