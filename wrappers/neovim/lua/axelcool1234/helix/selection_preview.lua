local position = require("axelcool1234.helix.position")

local M = {}
local selection_namespace = vim.api.nvim_create_namespace("axelcool1234-helix-selection")
local cursor_namespace = vim.api.nvim_create_namespace("axelcool1234-helix-cursor")
local scoped_window

local function scope_to_current_window()
  local win = vim.api.nvim_get_current_win()
  if scoped_window == win then
    return
  end

  -- This is the same window-scoping API that vim.hl uses for transient marks.
  local scope = { wins = { win } }
  vim.api.nvim__ns_set(selection_namespace, scope)
  vim.api.nvim__ns_set(cursor_namespace, scope)
  scoped_window = win
end

local function cursor_cell(buffer, range, last_row)
  local row, column = unpack(range:cursor())
  if row > last_row then
    return last_row, position.cursor_max_column(buffer, last_row)
  end
  return row, column
end

local function render_cursor(buffer, row, line, column, id)
  local first = position.byte_col0_from_grapheme_col(line, column)
  local finish = position.byte_col0_from_grapheme_col(line, column + 1)
  local opts = {
    id = id,
    strict = false,
    virt_text_pos = "overlay",
    hl_mode = "combine",
    priority = 5000,
    right_gravity = false,
  }
  local stable = false
  if column >= 1 and first < finish then
    opts.hl_group = "Cursor"
    opts.end_col = finish
    local cell = line:sub(first + 1, finish)
    stable = cell ~= "\0"
    opts.virt_text = { { stable and cell or vim.fn.strtrans("\n"), "Cursor" } }
  else
    opts.virt_text_win_col = position.display_width(line:sub(1, first))
    opts.virt_text = { { " ", "Cursor" } }
  end
  vim.api.nvim_buf_set_extmark(buffer, cursor_namespace, row - 1, first, opts)
  return stable
end

function M.new()
  local preview = {}
  local rendered_tracker, rendered_primary

  function preview.clear()
    local buffer = preview.buffer
    if buffer and vim.api.nvim_buf_is_valid(buffer) then
      vim.api.nvim_buf_clear_namespace(buffer, selection_namespace, 0, -1)
      vim.api.nvim_buf_clear_namespace(buffer, cursor_namespace, 0, -1)
    end
    preview.buffer = nil
    rendered_tracker, rendered_primary = nil, nil
  end

  function preview.render(selection, native_cursors, tracker)
    preview.clear()
    if not selection then
      return
    end

    scope_to_current_window()
    local buffer = selection.buffer
    preview.buffer = buffer
    local stable = tracker ~= nil and not native_cursors
    local last_row = position.line_count(buffer)
    local rendered_row, line
    for index, range in ipairs(selection.ranges) do
      -- Visual endpoints can project differently after resolving the tracker.
      stable = stable and not (range.visual_anchor or range.visual_cursor)
      if not range:is_cursor() then
        local start_row, start_col = position.boundary_to_extmark(buffer, range:from())
        local end_row, end_col = position.boundary_to_extmark(buffer, range:to())
        vim.api.nvim_buf_set_extmark(buffer, selection_namespace, start_row, start_col, {
          end_row = end_row,
          end_col = end_col,
          hl_group = "Visual",
        })
      end

      if index ~= selection.primary_index and not native_cursors then
        local row, column = cursor_cell(buffer, range, last_row)
        if rendered_row ~= row then
          rendered_row = row
          line = position.line_text(buffer, row)
        end
        local ordinary = render_cursor(buffer, row, line, column)
        stable = stable and ordinary
      end
    end
    rendered_tracker = stable and tracker or nil
    rendered_primary = selection.primary_index
  end

  function preview.change_primary(selection, previous, tracker)
    local buffer = selection.buffer
    if rendered_tracker == tracker and rendered_primary == previous and preview.buffer == buffer
      and scoped_window == vim.api.nvim_get_current_win()
    then
      -- State has moved the native cursor onto the secondary mark to reuse.
      local row, col = unpack(vim.api.nvim_win_get_cursor(0))
      local point = { row - 1, col }
      local marks = vim.api.nvim_buf_get_extmarks(buffer, cursor_namespace, point, point, { limit = 1 })
      local mark = marks[1]
      if mark then
        local old_row, old_col = cursor_cell(buffer, selection.ranges[previous], position.line_count(buffer))
        local stable = render_cursor(buffer, old_row, position.line_text(buffer, old_row), old_col, mark[1])
        rendered_tracker = stable and tracker or nil
        rendered_primary = selection.primary_index
        return
      end
    end
    preview.render(selection, false, tracker)
  end

  return preview
end

return M
