local position = require("axelcool1234.helix.position")
local range_module = require("axelcool1234.helix.range")
local selection_module = require("axelcool1234.helix.selection")
local transaction = require("axelcool1234.helix.transaction")

local M = {}

local function empty_line_indent_width(buffer, row)
  local options = vim.bo[buffer]
  if options.indentexpr ~= "" then
    local previous_lnum = vim.v.lnum
    vim.v.lnum = row
    local ok, width = pcall(vim.fn.eval, options.indentexpr)
    vim.v.lnum = previous_lnum
    width = ok and tonumber(width) or nil
    if width then
      return width >= 0 and width or vim.fn.indent(row)
    end
  end
  if options.cindent or options.smartindent then
    local width = vim.fn.cindent(row)
    if width >= 0 then
      return width
    end
  end
  if options.autoindent then
    local previous = vim.fn.prevnonblank(row - 1)
    return previous > 0 and vim.fn.indent(previous) or 0
  end
  return 0
end

local function indent_text(buffer, width)
  width = math.max(width, 0)
  local options = vim.bo[buffer]
  if width == 0 or options.expandtab then
    return (" "):rep(width)
  end
  if options.vartabstop == "" then
    local tabstop = options.tabstop
    return ("\t"):rep(math.floor(width / tabstop)) .. (" "):rep(width % tabstop)
  end

  local tabs, column = 0, 0
  while column < width do
    local next_column = column + vim.fn.strdisplaywidth("\t", column)
    if next_column > width then
      break
    end
    tabs = tabs + 1
    column = next_column
  end
  return ("\t"):rep(tabs) .. (" "):rep(width - column)
end

function M.new(opts)
  local state = opts.state
  local state_module = opts.state_module
  local insert_preview = opts.insert_preview
  local history = opts.history
  local finish_key = "<Plug>(HelixFinishInsert)"
  local native_ns = vim.api.nvim_create_namespace("nvim.multicursor")
  local insert_ns = vim.api.nvim_create_namespace("axelcool1234-helix-insert")
  local active
  local insert = {}

  local function track_cell(buffer, cell, affinity)
    local row, col = position.boundary_to_extmark(buffer, position.boundary_before_cell(buffer, cell))
    return vim.api.nvim_buf_set_extmark(buffer, insert_ns, row, col, {
      right_gravity = transaction.affinity_gravity[affinity],
    })
  end

  local function track_anchors(buffer, specs)
    local marks = {}
    for index, spec in pairs(specs or {}) do
      marks[index] = track_cell(buffer, spec.pos, spec.affinity or "before")
    end
    return marks
  end

  local function tracked_cells(buffer, marks)
    local cells = {}
    for index, id in pairs(marks or {}) do
      local row, col = unpack(vim.api.nvim_buf_get_extmark_by_id(buffer, insert_ns, id, {}))
      if row then
        cells[index] = position.cell_after_boundary(buffer, position.boundary_from_byte(buffer, row, col))
      end
    end
    return cells
  end

  local function publish_selection(session, points, inserting)
    local buffer = session.buffer
    local ranges = insert_preview.build_live(buffer, points, tracked_cells(buffer, session.starts), tracked_cells(buffer, session.ends), session.selection)
    for index, entry in ipairs(ranges) do
      local point = points[index]
      if point and not position.cells_equal(point, entry:cursor()) then
        entry.visual_cursor = point
      end
    end
    state.set_preview_selection(selection_module.new(buffer, ranges, session.primary), {
      keep_cursor = true,
      sync_history = false,
      native_cursors = inserting and session.multicursor,
    })
  end

  local function place_cursors(session, points)
    local buffer = session.buffer
    session.has_external_cursors = #vim.api.nvim_buf_get_extmarks(buffer, native_ns, 0, -1, { limit = 1 }) > 0
    session.cursors = {}
    for index, point in ipairs(points) do
      if index ~= session.primary then
        local row, col = position.byte_before_cell(buffer, point)
        session.cursors[#session.cursors + 1] = vim.api.nvim_buf_set_extmark(buffer, native_ns, row, col, {})
      end
    end
  end

  local function clear_cursors(session)
    if session.has_external_cursors then
      for _, id in ipairs(session.cursors) do
        vim.api.nvim_buf_del_extmark(session.buffer, native_ns, id)
      end
    else
      vim.api.nvim_buf_clear_namespace(session.buffer, native_ns, 0, -1)
    end
  end

  local function opened_line_points(session)
    local buffer = session.buffer
    local points = { state_module.current_pos_1indexed() }
    for _, id in ipairs(session.cursors) do
      local row, col = unpack(vim.api.nvim_buf_get_extmark_by_id(buffer, native_ns, id, {}))
      if row then
        points[#points + 1] = position.cell_after_boundary(buffer, position.boundary_from_byte(buffer, row, col))
      end
    end
    table.sort(points, function(left, right)
      return position.compare_cells(left, right) < 0
    end)
    -- Multiple cursors can open lines from the same source line. Preserve
    -- the primary's original document order even when native replay swaps it.
    session.primary = math.min(session.primary, #points)
    return points
  end

  local function finish(session)
    if active ~= session then
      return
    end
    active = nil
    vim.api.nvim_del_augroup_by_id(session.group)
    local buffer = session.buffer
    if not vim.api.nvim_buf_is_valid(buffer) then
      state.exit_insert_mode()
      return
    end

    vim.keymap.del("n", finish_key, { buffer = buffer })
    local current = vim.api.nvim_get_current_buf() == buffer
    local points
    if current and session.command and session.multicursor then
      points = opened_line_points(session)
    elseif current and session.points then
      points = tracked_cells(buffer, session.points)
    end
    if session.multicursor then
      clear_cursors(session)
    end
    local temporary = session.temporary_eof
    if current and temporary and not vim.bo[buffer].endofline and position.line_count(buffer) == temporary.row
      and position.line_text(buffer, temporary.row) == ""
    then
      -- An untouched empty EOF line can return to its logical representation.
      local unchanged = vim.api.nvim_buf_get_changedtick(buffer) == temporary.untouched_tick
      local joined = pcall(vim.cmd, "silent undojoin")
      local seq = vim.fn.changenr()
      vim.api.nvim_buf_set_lines(buffer, temporary.row - 1, temporary.row, true, {})
      vim.bo[buffer].endofline = true
      if unchanged and joined and seq ~= temporary.before_seq and vim.fn.changenr() == seq and vim.fn.mode() == "n" then
        -- Both structural changes are in one step with no net text changes.
        vim.cmd.undo({ mods = { silent = true } })
      end
      if unchanged and not temporary.was_modified then
        vim.bo[buffer].modified = false
      end
    end

    if points and points[session.primary] then
      if session.selection.exit_cursor_left then
        for index, point in ipairs(points) do
          points[index] = position.prev_pos(buffer, point)
        end
      end
      publish_selection(session, points, false)
      state_module.move_cursor_to_pos(points[session.primary])
    end

    vim.api.nvim_buf_clear_namespace(buffer, insert_ns, 0, -1)
    if session.lifecycle.on_finish then
      session.lifecycle.on_finish()
    end
    state.exit_insert_mode({ consume_escape_once = points ~= nil })
  end

  function insert.start(selection, config)
    config = config or {}
    if active then
      finish(active)
    end

    state.exit_extend_mode()
    local buffer = selection.buffer
    local session = {
      buffer = buffer,
      group = vim.api.nvim_create_augroup("axelcool1234-helix-insert", { clear = true }),
      lifecycle = config.lifecycle or {},
      selection = config.selection or {},
      command = config.command,
      temporary_eof = config.temporary_eof,
      primary = selection.primary_index,
      multicursor = selection:len() > 1,
    }
    active = session

    local points = vim.tbl_map(function(range)
      return range:cursor()
    end, selection.ranges)
    local last_line = position.line_count(buffer)
    local join_previous_change = session.lifecycle.join_previous_change
    if session.command == "O" and points[#points][1] > last_line then
      if session.multicursor then
        -- Represent the logical row after the final LF as a physical empty
        -- line so native O can open above it as part of the same undo.
        vim.api.nvim_buf_set_lines(buffer, last_line, last_line, false, { "" })
        vim.bo[buffer].endofline = false
        join_previous_change = true
      else
        session.command = "o"
      end
    end
    state_module.move_cursor_to_pos(points[session.primary])
    if session.multicursor then
      place_cursors(session, points)
    end
    if session.command then
      state.clear_preview()
      state.enter_insert_mode()
    elseif session.multicursor or session.selection.selection_anchors or config.track_endpoint then
      state.enter_insert_mode()
      session.points = {}
      for index, point in ipairs(points) do
        session.points[index] = track_cell(buffer, point, "after")
      end
      session.starts = track_anchors(buffer, session.selection.selection_anchors)
      session.ends = track_anchors(buffer, session.selection.selection_ends)
      -- The highlights track text through extmark gravity. Neovim updates the
      -- native cursors and mirrors text without rebuilding the preview in Lua.
      publish_selection(session, points, true)
    elseif state.preview_active() then
      state.clear_preview()
    end

    vim.keymap.set("n", finish_key, function()
      finish(session)
    end, { buffer = buffer, nowait = true })
    vim.api.nvim_create_autocmd("ModeChanged", {
      group = session.group,
      pattern = "i*:n",
      callback = function()
        if vim.api.nvim_get_current_buf() == buffer then
          -- The core commits the native cascade after the mode change.
          -- Restore the Helix selections before the next Normal-mode key.
          session.finish_queued = true
          vim.api.nvim_feedkeys(vim.keycode(finish_key), "mi", false)
        end
      end,
    })
    vim.api.nvim_create_autocmd("BufLeave", {
      group = session.group,
      buffer = buffer,
      callback = function()
        finish(session)
      end,
    })
    if not session.multicursor then
      vim.api.nvim_create_autocmd("InsertLeave", {
        group = session.group,
        buffer = buffer,
        callback = function()
          if not session.finish_queued and vim.fn.mode(1) == "n" then
            finish(session)
          end
        end,
      })
    end
    if join_previous_change then
      pcall(vim.cmd, "silent! undojoin")
    end
    if session.multicursor or session.command then
      -- A typed Insert entry starts the cascade even inside feedkeys().
      -- During recording, the original typed mapping supplies that context.
      vim.api.nvim_feedkeys(session.command or "i", vim.fn.reg_recording() == "" and "nit" or "ni", false)
    else
      vim.cmd.startinsert()
    end
  end

  function insert.at_line_boundary(edge)
    local preview = state.preview_selection()
    local source = preview or state.current_selection()
    local buffer = source.buffer
    local last_row = position.line_count(buffer)
    local targets, by_row, snapshot_entries = {}, {}, {}
    local primary
    local edit
    local temporary_eof
    local changed_text = false
    for index, entry in ipairs(source.ranges) do
      local row = entry:cursor_row()
      local target = by_row[row]
      if not target then
        local line = position.line_text(buffer, row)
        local column, indent
        if line == "" then
          indent = indent_text(buffer, empty_line_indent_width(buffer, row))
          column = 1
        elseif edge == "start" then
          local byte = vim.fn.match(line, [[\S]])
          column = byte < 0 and 1 or position.grapheme_col_from_byte_col0(line, byte)
        else
          column = position.grapheme_count(line) + 1
        end

        local snapshot = range_module.cursor_cell(buffer, { row, column })
        snapshot.goal_display_col = position.display_col_from_grapheme_col(line, column)
        target = #targets + 1
        by_row[row] = target
        snapshot_entries[target] = snapshot
        targets[target] = { row, column + (indent and #indent or 0) }
        if row > last_row or (indent and indent ~= "") then
          edit = edit or transaction.new(buffer)
          local text = indent
          if row > last_row and text == "" then
            temporary_eof = { row = row, was_modified = vim.bo[buffer].modified, before_seq = vim.fn.changenr() }
            text = "\n"
          else
            changed_text = true
          end
          edit:insert(position.boundary(row, 0), text)
        end
      end
      if index == source.primary_index then
        primary = target
      end
    end

    local snapshot = selection_module.new(buffer, snapshot_entries, primary)
    local change = history.undo_scope(snapshot)
    if preview then
      state.clear_preview({ keep_extend_mode = true })
    end
    local selection = snapshot
    if edit then
      edit:apply()
      if temporary_eof then
        -- The existing final newline is now the separator before the new row.
        vim.bo[buffer].endofline = false
        if not changed_text then
          temporary_eof.untouched_tick = vim.api.nvim_buf_get_changedtick(buffer)
        end
      end
      local entries = vim.tbl_map(function(point)
        return range_module.cursor_cell(buffer, point)
      end, targets)
      selection = selection_module.new(buffer, entries, primary)
    end
    insert.start(selection, {
      lifecycle = change.lifecycle(edit ~= nil),
      track_endpoint = true,
      temporary_eof = temporary_eof,
    })
  end

  function insert.at_selection_edge(edge)
    local selection, snapshot, config = insert_preview.plan(state.current_selection(), edge)
    insert.start(selection, {
      selection = config,
      lifecycle = history.undo_scope(snapshot).lifecycle(false),
      track_endpoint = edge == "start",
    })
  end

  function insert.open_line(command)
    local selection = state.current_selection()
    insert.start(selection, {
      command = command,
      lifecycle = history.undo_scope(selection).lifecycle(false),
    })
  end

  return insert
end

return M
