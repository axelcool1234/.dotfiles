local position = require("axelcool1234.helix.position")
local range_module = require("axelcool1234.helix.range")
local selection_module = require("axelcool1234.helix.selection")

local M = {}

local function anchored_entries(buffer, points, anchors)
  local entries = {}
  for index, point in ipairs(points) do
    if point then
      local anchor = anchors and anchors[index] or nil
      if anchor then
        entries[#entries + 1] = range_module.from_span_cells(buffer, anchor, point)
      else
        entries[#entries + 1] = range_module.cursor_cell(buffer, point)
      end
    end
  end

  return entries
end

local function bounded_entries(buffer, points, start_anchors, end_anchors)
  local entries = {}

  for index, point in ipairs(points) do
    local start_anchor = start_anchors[index]
    local end_anchor = end_anchors[index]
    if start_anchor and end_anchor then
      -- `i` inserts at the normalized start of the selection, so that edge
      -- becomes the active cursor when the insert session rebuilds it.
      entries[#entries + 1] = range_module.from_span_cells(buffer, end_anchor, start_anchor)
    elseif start_anchor then
      entries[#entries + 1] = range_module.cursor_cell(buffer, start_anchor)
    elseif end_anchor then
      entries[#entries + 1] = range_module.cursor_cell(buffer, end_anchor)
    else
      entries[#entries + 1] = range_module.cursor_cell(buffer, point)
    end
  end

  return entries
end

function M.build_live(buffer, points, anchors, end_anchors, selection_config)
  selection_config = selection_config or {}
  if selection_config.preview_ranges == "between_anchors" then
    return bounded_entries(buffer, points, anchors or {}, end_anchors or {})
  end

  return anchored_entries(buffer, points, anchors)
end

function M.plan(source, edge)
  local buffer = source.buffer
  local entries, snapshots, anchors, ends = {}, {}, {}, {}
  local has_selection = false
  for index, entry in ipairs(source.ranges) do
    local selected = not entry:is_cursor()
    local point, opposite
    if edge == "start" then
      point = entry:start_cell()
      if selected then
        has_selection = true
        opposite = entry:end_cell()
        anchors[index] = { pos = point, affinity = "after" }
        ends[index] = { pos = opposite, affinity = "after" }
      end
    else
      point = position.next_pos(buffer, entry:end_cell())
      opposite = selected and entry:start_cell() or entry:cursor()
      anchors[index] = { pos = opposite, affinity = "before" }
    end

    local collapsed = range_module.cursor_cell(buffer, point)
    local cursor = collapsed:cursor()
    local snapshot = opposite and range_module.from_span_cells(buffer, opposite, cursor)
      or range_module.cursor_cell(buffer, cursor)
    if not position.cells_equal(cursor, snapshot:cursor()) then
      snapshot.visual_cursor = cursor
    end
    snapshot.goal_display_col = position.display_col(buffer, cursor)
    entries[index], snapshots[index] = collapsed, snapshot
  end

  local config
  if edge == "start" then
    config = has_selection and {
      selection_anchors = anchors,
      selection_ends = ends,
      preview_ranges = "between_anchors",
    } or {}
  else
    config = { selection_anchors = anchors, exit_cursor_left = true }
  end
  return selection_module.new(buffer, entries, source.primary_index),
    selection_module.new(buffer, snapshots, source.primary_index),
    config
end

return M
