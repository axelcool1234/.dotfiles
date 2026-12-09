local position = require("axelcool1234.helix.position")
local range = require("axelcool1234.helix.range")
local repeat_module = require("axelcool1234.helix.repeat_motion")
local selection = require("axelcool1234.helix.selection")

local M = {}
local lower_column = { key = "col" }
local upper_column = { key = "col", bound = "upper" }

function M.sorted(buffer)
  local diagnostics = vim.diagnostic.get(buffer)
  table.sort(diagnostics, function(left, right)
    if left.lnum == right.lnum then
      return left.col < right.col
    end
    return left.lnum < right.lnum
  end)
  return diagnostics
end

function M.range(buffer, diagnostic, forward)
  local row = diagnostic.lnum + 1
  local start = { row, position.grapheme_col_from_byte_col0(position.line_text(buffer, row), diagnostic.col) }
  local finish = start
  if diagnostic.end_lnum ~= nil and diagnostic.end_col ~= nil then
    local end_row = diagnostic.end_lnum + 1
    local boundary = {
      end_row,
      position.grapheme_col_from_byte_col0(position.line_text(buffer, end_row), diagnostic.end_col),
    }
    if not position.cells_equal(start, boundary) then
      finish = position.prev_pos(buffer, boundary)
    end
  end
  if forward then
    return range.from_span_cells(buffer, start, finish)
  end
  return range.from_span_cells(buffer, finish, start)
end

function M.index(buffer)
  local rows, by_row = {}, {}
  local row, line, entries
  for _, diagnostic in ipairs(M.sorted(buffer)) do
    if row ~= diagnostic.lnum + 1 then
      row = diagnostic.lnum + 1
      line = position.line_text(buffer, row)
      entries = {}
      rows[#rows + 1] = row
      by_row[row] = entries
    end
    local col = position.grapheme_col_from_byte_col0(line, diagnostic.col)
    -- Positions within the same grapheme share one navigation stop.
    if #entries == 0 or entries[#entries].col ~= col then
      entries[#entries + 1] = { col = col, diagnostic = diagnostic }
    end
  end
  return { buffer = buffer, rows = rows, by_row = by_row }
end

local function nearest(index, cursor, forward)
  local rows = index.rows
  local row_index = vim.list.bisect(rows, cursor[1])
  if rows[row_index] == cursor[1] then
    local entries = index.by_row[cursor[1]]
    local key = { col = cursor[2] }
    local col_index = forward and vim.list.bisect(entries, key, upper_column)
      or vim.list.bisect(entries, key, lower_column) - 1
    if entries[col_index] then
      return entries[col_index].diagnostic
    end
    if forward then
      row_index = row_index + 1
    end
  end
  local entries = index.by_row[rows[forward and row_index or row_index - 1]]
  if entries then
    return entries[forward and 1 or #entries].diagnostic
  end
end

function M.relative(index, cursor, forward, count)
  local target
  for _ = 1, count do
    local diagnostic = nearest(index, cursor, forward)
    if not diagnostic then
      break
    end
    target = M.range(index.buffer, diagnostic, forward)
    cursor = target:cursor()
  end
  return target
end

function M.new(opts)
  local state = opts.state
  local commands = {}

  local function show_current()
    vim.diagnostic.open_float(0, { scope = "cursor", focusable = false })
  end

  local function jump_relative(direction, count, steps)
    local index = M.index(vim.api.nvim_get_current_buf())
    if #index.rows == 0 then
      return
    end
    local forward = direction == "forward"
    local moved = false
    for _ = 1, steps do
      local before = opts.capture()
      local extend = before.extend_mode
      local found = false
      local updated = before.selection:transform(function(entry)
        local target = M.relative(index, entry:cursor(), forward, count)
        if not target then
          return entry
        end
        found = true
        return extend and range.from_span_cells(index.buffer, entry:anchor_cell(), target:cursor()) or target
      end)
      if not found then
        break
      end
      state.set_preview_selection(updated)
      if not extend then
        state.exit_extend_mode()
      end
      opts.push_if_moved(before, "diagnostic")
      moved = true
    end
    if moved then
      show_current()
    end
  end

  function commands.goto_diagnostic(direction)
    opts.repeat_motion.remember_counted(function(steps)
      jump_relative(direction, 1, steps)
    end, function(steps)
      jump_relative(repeat_module.opposite(direction), 1, steps)
    end)
    jump_relative(direction, vim.v.count1, 1)
  end

  local function jump_edge(edge)
    local buffer = vim.api.nvim_get_current_buf()
    local ordered = M.sorted(buffer)
    if #ordered == 0 then
      vim.notify("No diagnostics in current buffer", vim.log.levels.INFO)
      return
    end

    local before = opts.capture()
    local diagnostic = edge == "last" and ordered[#ordered] or ordered[1]
    state.set_preview_selection(selection.single(buffer, M.range(buffer, diagnostic, true)))
    state.exit_extend_mode()
    opts.push_if_moved(before, "diagnostic-edge")
    show_current()
  end

  function commands.goto_edge_diagnostic(edge)
    opts.repeat_motion.remember_counted(function()
      jump_edge(edge)
    end, function()
      jump_edge(repeat_module.opposite(edge))
    end)
    jump_edge(edge)
  end

  return commands
end

return M
