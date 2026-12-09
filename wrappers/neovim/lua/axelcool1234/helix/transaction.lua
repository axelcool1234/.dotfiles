local position = require("axelcool1234.helix.position")
local range_module = require("axelcool1234.helix.range")
local replacement_selection = require("axelcool1234.helix.replacement_selection")
local selection_module = require("axelcool1234.helix.selection")

local M = {}
local Transaction = {}
Transaction.__index = Transaction
local Tracker = {}
Tracker.__index = Tracker

local affinity_gravity = {
  before = false,
  before_sticky = false,
  after = true,
  after_sticky = true,
}

local function point_mark(buffer, namespace, point, affinity)
  local row, col = position.boundary_to_extmark(buffer, point)
  return vim.api.nvim_buf_set_extmark(buffer, namespace, row, col, {
    right_gravity = affinity_gravity[affinity] ~= false,
  })
end

local function resolve_mark(buffer, namespace, mark)
  local byte_pos = vim.api.nvim_buf_get_extmark_by_id(buffer, namespace, mark, {})
  if #byte_pos == 0 then
    return nil
  end
  return position.boundary_from_byte(buffer, byte_pos[1], byte_pos[2])
end

local endpoint_affinities = {
  -- Include text inserted at either edge of the range.
  outside = { from = "before_sticky", to = "after_sticky" },
  -- Exclude text inserted immediately outside the range.
  inside = { from = "after_sticky", to = "before_sticky" },
  -- Keep both endpoints on the same side of an insertion.
  before = { from = "before_sticky", to = "before_sticky" },
  after = { from = "after_sticky", to = "after_sticky" },
}

local function range_mark(buffer, namespace, range, edges)
  local row, col = position.boundary_to_extmark(buffer, range:from())
  local end_row, end_col = position.boundary_to_extmark(buffer, range:to())
  return vim.api.nvim_buf_set_extmark(buffer, namespace, row, col, {
    end_row = end_row,
    end_col = end_col,
    right_gravity = affinity_gravity[edges.from],
    end_right_gravity = affinity_gravity[edges.to],
  })
end

local function track_marks(buffer, namespace, range, mode, affinity)
  if range:is_empty() and mode == "span" then
    return {
      id = range_mark(buffer, namespace, range, endpoint_affinities.outside),
      direction = 1,
      kind = range.kind,
    }
  end
  local edges = endpoint_affinities[affinity] or endpoint_affinities.outside
  local marks = {
    id = range:is_empty() and point_mark(buffer, namespace, range.head, edges.to)
      or range_mark(buffer, namespace, range, edges),
    direction = range:direction(),
    kind = range.kind,
    goal_display_col = range.goal_display_col,
  }
  if range.visual_cursor then
    marks.visual_cursor = point_mark(buffer, namespace, position.boundary_before_cell(buffer, range.visual_cursor), "after_sticky")
  end
  if range.visual_anchor then
    marks.visual_anchor = point_mark(buffer, namespace, position.boundary_before_cell(buffer, range.visual_anchor), "after_sticky")
  end
  return marks
end

local function range_from_marks(buffer, namespace, marks, expand_collapsed)
  local row, col, details = unpack(vim.api.nvim_buf_get_extmark_by_id(buffer, namespace, marks.id, { details = true }))
  if not row then
    return nil
  end
  local from = position.boundary_from_byte(buffer, row, col)
  local to = details.end_row and position.boundary_from_byte(buffer, details.end_row, details.end_col) or from
  local visual_cursor
  if marks.visual_cursor then
    local boundary = resolve_mark(buffer, namespace, marks.visual_cursor)
    if not boundary then
      return nil
    end
    visual_cursor = position.cell_after_boundary(buffer, boundary)
  end
  local visual_anchor
  if marks.visual_anchor then
    local boundary = resolve_mark(buffer, namespace, marks.visual_anchor)
    if not boundary then
      return nil
    end
    visual_anchor = position.cell_after_boundary(buffer, boundary)
  end
  -- Only a ranged extmark has an end. The original empty selections use points.
  if expand_collapsed and marks.kind == "selection" and details.end_row and position.boundaries_equal(from, to) then
    -- A deleted selection becomes a forward one-cell selection at the
    -- deletion point. At EOF the boundary after that cell is still EOF.
    to = position.boundary_after_cell(buffer, position.cell_after_boundary(buffer, from))
  elseif marks.direction < 0 then
    from, to = to, from
  end
  return range_module.from_boundaries(buffer, from, to, {
    goal_display_col = marks.goal_display_col,
    kind = marks.kind,
    visual_cursor = visual_cursor,
    visual_anchor = visual_anchor,
  })
end

function Tracker:resolve(opts)
  opts = opts or {}
  local ranges = {}
  for index, marks in ipairs(self.marks) do
    local range = range_from_marks(self.buffer, self.namespace, marks, opts.expand_collapsed)
    if not range and (opts.strict or not self.fallback_ranges) then
      return nil
    end
    ranges[index] = range or self.fallback_ranges[index]:copy()
  end
  if opts.keep ~= true then
    self:clear()
  end
  return ranges
end

function Tracker:resolve_selection(opts)
  assert(self.primary_index, "range tracker does not represent a Selection")
  local ranges = self:resolve(opts)
  if not ranges then
    return nil
  end
  return selection_module.new(self.buffer, ranges, self.primary_index)
end

function Tracker:has_all_marks(ids)
  if self.cleared then
    return false
  end
  for _, marks in ipairs(self.marks) do
    if not ids[marks.id]
      or (marks.visual_cursor and not ids[marks.visual_cursor])
      or (marks.visual_anchor and not ids[marks.visual_anchor])
    then
      return false
    end
  end
  return true
end

function Tracker:clear()
  if self.cleared then
    return
  end
  for _, marks in ipairs(self.marks) do
    pcall(vim.api.nvim_buf_del_extmark, self.buffer, self.namespace, marks.id)
    if marks.visual_cursor then
      pcall(vim.api.nvim_buf_del_extmark, self.buffer, self.namespace, marks.visual_cursor)
    end
    if marks.visual_anchor then
      pcall(vim.api.nvim_buf_del_extmark, self.buffer, self.namespace, marks.visual_anchor)
    end
  end
  self.cleared = true
end

local function validate_edits(edits)
  table.sort(edits, function(left, right)
    return range_module.starts_before(left.range, right.range)
  end)
  local previous
  for _, edit in ipairs(edits) do
    if previous and position.compare_boundaries(previous.range:to(), edit.range:from()) > 0 then
      error("transaction edits must be ordered and non-overlapping")
    end
    previous = edit
  end
end

local function append_edit(self, range, replacement)
  self.edits[#self.edits + 1] = {
    range = range,
    replacement = replacement == nil and "" or replacement,
  }
  return self
end

function Transaction:replace(range, replacement)
  return append_edit(self, range_module.copy(self.buffer, range), replacement)
end

-- Adapter for byte-oriented editor APIs (Tree-sitter, LSP and option-derived
-- delimiters). Bytes enter the model here and are converted immediately.
function Transaction:replace_bytes(start_row0, start_col0, end_row0, end_col0, replacement)
  local range = range_module.from_byte_range(self.buffer, start_row0, start_col0, end_row0, end_col0)
  return append_edit(self, range, replacement)
end

function Transaction:insert(point, text)
  local range = range_module.from_boundaries(self.buffer, point, point)
  return append_edit(self, range, text)
end

local function range_affinity(range, opts)
  if opts.point_affinity and range:is_empty() then
    return opts.point_affinity
  end
  return opts.affinity or "outside"
end

function Transaction:track_range(range, opts)
  opts = opts or {}
  self.tracked_ranges[#self.tracked_ranges + 1] = {
    range = range_module.copy(self.buffer, range),
    mode = "range",
    affinity = range_affinity(range, opts),
    expand_collapsed = opts.expand_collapsed,
  }
  return #self.tracked_ranges
end

function Transaction:track_insertion(point)
  self.tracked_ranges[#self.tracked_ranges + 1] = {
    range = range_module.from_boundaries(self.buffer, point, point),
    mode = "span",
  }
  return #self.tracked_ranges
end

function Transaction:track_selection(selection, opts)
  assert(selection.buffer == self.buffer, "transaction and selection buffers must match")
  assert(self.tracked_selection == nil, "a transaction can track only one resulting selection")
  local first = #self.tracked_ranges + 1
  for _, range in ipairs(selection.ranges) do
    self:track_range(range, opts)
  end
  self.tracked_selection = {
    first = first,
    count = #selection.ranges,
    primary_index = selection.primary_index,
  }
  return self
end

local function apply_edit(buffer, edit)
  local start_row, start_col = edit.start_row, edit.start_col
  local end_row, end_col = edit.end_row, edit.end_col
  local last_row = position.line_count(buffer)
  if end_row < last_row then
    vim.api.nvim_buf_set_text(buffer, start_row, start_col, end_row, end_col, edit.replacement)
    return
  end

  local replacement = edit.replacement
  if type(replacement) == "table" then
    replacement = table.concat(replacement, "\n")
  end
  local after_newline = start_row >= last_row
  if after_newline and replacement == "" then
    return
  end

  -- The final newline lives in 'endofline', outside Neovim's text API.
  local final_newline = replacement:sub(-1) == "\n"
  if after_newline then
    -- The line API consumes one trailing separator in string mode.
    vim.api.nvim_buf_set_lines(buffer, last_row, last_row, false, replacement)
  else
    local text = final_newline and replacement:sub(1, -2) or replacement
    local last_col = #position.line_text(buffer, last_row)
    vim.api.nvim_buf_set_text(buffer, start_row, start_col, last_row - 1, last_col, text)
  end
  vim.bo[buffer].endofline = final_newline
end

function Transaction:apply()
  validate_edits(self.edits)

  -- Resolve all coordinates from the original text. An edit to the right
  -- can join with an earlier grapheme before its own replacement runs.
  -- Keep the logical EOF row distinct from the end of the last line.
  for _, edit in ipairs(self.edits) do
    edit.start_row, edit.start_col = position.boundary_to_extmark(self.buffer, edit.range:from())
    if edit.range:is_empty() then
      edit.end_row, edit.end_col = edit.start_row, edit.start_col
    else
      edit.end_row, edit.end_col = position.boundary_to_extmark(self.buffer, edit.range:to())
    end
  end

  local namespace = vim.api.nvim_create_namespace("axelcool1234-helix-transaction")
  vim.api.nvim_buf_clear_namespace(self.buffer, namespace, 0, -1)
  local groups = self.map_adjacent_replacements and replacement_selection.groups(self.buffer, self.edits) or {}

  local tracked_marks = {}
  for index, tracked in ipairs(self.tracked_ranges) do
    local group = groups[index]
    tracked_marks[index] = (not group or index == group.first)
      and track_marks(self.buffer, namespace, tracked.range, tracked.mode, tracked.affinity)
  end

  for index = #self.edits, 1, -1 do
    apply_edit(self.buffer, self.edits[index])
  end

  local ranges = {}
  for index, marks in ipairs(tracked_marks) do
    if marks then
      local group = groups[index]
      if group then
        local row, col = unpack(vim.api.nvim_buf_get_extmark_by_id(self.buffer, namespace, marks.id, {}))
        replacement_selection.resolve(self.buffer, group, row, col, ranges)
      else
        ranges[index] = range_from_marks(self.buffer, namespace, marks, self.tracked_ranges[index].expand_collapsed)
      end
    end
  end

  local selection
  if self.tracked_selection then
    local tracked = {}
    for index = 1, self.tracked_selection.count do
      tracked[index] = ranges[self.tracked_selection.first + index - 1]
    end
    selection = selection_module.new(self.buffer, tracked, self.tracked_selection.primary_index)
  end

  vim.api.nvim_buf_clear_namespace(self.buffer, namespace, 0, -1)
  return { ranges = ranges, selection = selection }
end

function M.new(buffer)
  return setmetatable({
    buffer = buffer,
    edits = {},
    tracked_ranges = {},
    tracked_selection = nil,
  }, Transaction)
end

local function plan_selection(selection, replacement, map_adjacent)
  local edit
  for index, range in ipairs(selection.ranges) do
    local text = replacement(range, index)
    if text ~= nil then
      edit = edit or M.new(selection.buffer):track_selection(selection)
      edit:replace(range, text)
      if map_adjacent then
        edit.edits[#edit.edits].selection_index = index
      end
    end
  end
  if edit then
    edit.map_adjacent_replacements = map_adjacent
  end
  return edit
end

-- Replace selection spans in order, with an optional skipped span (nil).
function M.replace_selection(selection, replacement)
  return plan_selection(selection, replacement, true)
end

-- Plan only changed ranges, but keep the original selection (including the
-- primary and direction) available for tracking across the other replacements.
function M.transform_selection(selection, transform)
  return plan_selection(selection, function(range, index)
    local text = range:text()
    local replacement = transform(text, index)
    if replacement ~= text then
      return replacement
    end
  end)
end

local function append_terminated_text(buffer, row, col, text)
  -- Append at the true end so right-gravity marks at EOF follow the text.
  -- The trailing empty API row is represented by 'endofline' on disk.
  vim.api.nvim_buf_set_text(buffer, row, col, row, col, text)
  vim.api.nvim_buf_set_lines(buffer, -2, -1, true, {})
  vim.bo[buffer].endofline = true
end

-- Row offsets refer to the original buffer. Preserve the order and exact
-- bytes of register values that share an offset, including partial lines.
function M.insert_linewise(buffer, insertions, return_spans)
  local last = position.line_count(buffer)
  local final_newline = position.has_final_newline(buffer)
  local tail = not final_newline and #position.line_text(buffer, last)
  local empty = last == 1 and tail == 0
  local groups = {}
  for index, insertion in ipairs(insertions) do
    local offset = empty and last or math.min(insertion.offset, last)
    local group = groups[offset]
    if not group then
      group = { texts = {}, members = {} }
      groups[offset] = group
    end
    group.texts[#group.texts + 1] = insertion.payload.text
    group.members[#group.members + 1] = index
  end

  local offsets = vim.tbl_keys(groups)
  table.sort(offsets)
  local spans, inserted = {}, 0
  local previous_row, previous_col
  for _, offset in ipairs(offsets) do
    local group = groups[offset]
    local at_unterminated_end = offset == last and not final_newline
    group.row = at_unterminated_end and last - 1 or offset
    group.col = at_unterminated_end and tail or 0
    local row = group.row + inserted
    -- An insertion before the last physical row can leave a partial row
    -- in front of its text. Its prefix shifts a later insertion at EOF.
    local col = group.col + (group.row == previous_row and previous_col or 0)
    for _, index in ipairs(group.members) do
      local payload = insertions[index].payload
      local end_row = row + payload.breaks
      local end_col = payload.breaks == 0 and col + payload.tail or payload.tail
      if return_spans then
        spans[index] = { start_row = row, start_col = col, end_row = end_row, end_col = end_col }
      end
      row, col = end_row, end_col
    end
    inserted = row - group.row
    previous_row, previous_col = group.row, col
  end
  for index = #offsets, 1, -1 do
    local offset = offsets[index]
    local group = groups[offset]
    local text = table.concat(group.texts)
    local terminated = text:sub(-1) == "\n"
    if text ~= "" then
      if offset == last and not final_newline and terminated then
        append_terminated_text(buffer, group.row, group.col, text)
      elseif offset == last and final_newline then
        vim.api.nvim_buf_set_lines(buffer, offset, offset, true, text)
        vim.bo[buffer].endofline = terminated
      elseif terminated then
        vim.api.nvim_buf_set_lines(buffer, offset, offset, true, text)
      else
        vim.api.nvim_buf_set_text(buffer, group.row, group.col, group.row, group.col, text)
      end
    end
  end
  return spans
end

-- Counts are keyed by original row offset, as in insert_linewise(). The line
-- API consumes the last separator of the string and inserts that many rows.
function M.insert_line_breaks(buffer, counts)
  if not next(counts) then
    return
  end
  local last = position.line_count(buffer)
  local final_newline = position.has_final_newline(buffer)
  local tail = not final_newline and (counts[last] or last == 1) and position.line_text(buffer, last)
  if not final_newline and last == 1 and tail == "" then
    append_terminated_text(buffer, 0, 0, ("\n"):rep((counts[0] or 0) + (counts[1] or 0)))
    return
  end

  local offsets = vim.tbl_keys(counts)
  table.sort(offsets)
  for index = #offsets, 1, -1 do
    local offset = offsets[index]
    local count = counts[offset]
    if offset == last and not final_newline then
      append_terminated_text(buffer, last - 1, #tail, ("\n"):rep(count))
    else
      vim.api.nvim_buf_set_lines(buffer, offset, offset, true, ("\n"):rep(count))
    end
  end
end

-- Track logical ranges across edits performed outside Transaction. This is the
-- only escape hatch needed for editor commands and LSP formatting that mutate
-- the buffer themselves; callers still work entirely in logical coordinates.
function M.track_ranges(buffer, ranges, opts)
  opts = opts or {}
  local namespace = opts.namespace or vim.api.nvim_create_namespace("axelcool1234-helix-range-tracker")
  local tracker = setmetatable({
    buffer = buffer,
    namespace = namespace,
    fallback_ranges = opts.fallback ~= false and {} or nil,
    marks = {},
    cleared = false,
  }, Tracker)
  for index, range in ipairs(ranges) do
    local logical = range_module.copy(buffer, range)
    if tracker.fallback_ranges then
      tracker.fallback_ranges[index] = logical
    end
    tracker.marks[index] = track_marks(buffer, namespace, logical, "range", range_affinity(logical, opts))
  end
  return tracker
end

function M.track_selection(selection, opts)
  local tracker = M.track_ranges(selection.buffer, selection.ranges, opts)
  tracker.primary_index = selection.primary_index
  return tracker
end

M.affinity_gravity = affinity_gravity
M.endpoint_affinities = endpoint_affinities

return M
