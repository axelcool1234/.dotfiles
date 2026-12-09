local position = require("axelcool1234.helix.position")
local range_module = require("axelcool1234.helix.range")
local regex = require("axelcool1234.helix.regex")
local selection_module = require("axelcool1234.helix.selection")
local state_module = require("axelcool1234.helix.state")
local word = require("axelcool1234.helix.word")

local M = {}
local finish_incremental_search_key = "<Plug>(HelixFinishIncrementalSearch)"

local function selection_search_fragment(buffer, entry, detect_word_boundaries)
  local text = entry:text()
  if text == "" then
    return nil
  end

  local escaped = text:gsub("\\", "\\\\")
  escaped = escaped:gsub("([%^%$%(%)%%%.%[%]%*%+%-%?%{%}%|<>])", "\\%1")
  escaped = escaped:gsub("\n", "\\n")
  escaped = escaped:gsub("%z", "%%x00")

  if not detect_word_boundaries then
    return escaped
  end

  local start_cell, end_cell = entry:start_cell(), entry:end_cell()
  local start_char = position.cell_text(buffer, start_cell)
  local end_char = position.cell_text(buffer, end_cell)
  local prev_pos = position.prev_pos(buffer, start_cell)
  local next_pos = position.next_pos(buffer, end_cell)
  local prev_char = nil
  local next_char = nil
  if not position.cells_equal(prev_pos, start_cell) then
    prev_char = position.cell_text(buffer, prev_pos)
  end
  if not position.cells_equal(next_pos, end_cell) then
    next_char = position.cell_text(buffer, next_pos)
  end

  if word.category(start_char) == "word" and word.category(prev_char) ~= "word" then
    escaped = "<" .. escaped
  end

  if word.category(end_char) == "word" and word.category(next_char) ~= "word" then
    escaped = escaped .. ">"
  end

  return escaped
end

local function bytecol_to_charcol(buffer, row, bytecol)
  local line = position.line_text(buffer, row)
  return position.grapheme_col_from_byte_col0(line, math.max(bytecol - 1, 0))
end

local function pinned_match_end(first, pattern)
  local row, col = first[1], first[2]
  vim.api.nvim_win_set_cursor(0, { row, 0 })
  -- Pin the regex to the exact start picked by the directional search.
  -- Reporting the exclusive end with \zs distinguishes one-cell matches
  -- from empty ones and lets a match end just after a newline.
  local endpoint = ([[\v%%%dc%%(%s\v)\zs]]):format(col, pattern)
  return vim.fn.searchpos(endpoint, "cnW", row)
end

local function line_match_end(buffer, first, pattern)
  for _, match in ipairs(vim.fn.matchbufline(buffer, pattern, first[1], first[1])) do
    if match.byteidx == first[2] - 1 then
      return { first[1], first[2] + #match.text }
    end
  end
end

function M.new(opts)
  local state, registers, feedkeys = opts.state, opts.registers, opts.feedkeys
  local search = {}
  local active_session
  local ignored_cursor_moves = 0

  local function suspend_incremental_search_cursor_clear(count)
    ignored_cursor_moves = math.max(ignored_cursor_moves, count or 1)
  end

  function search.consume_cursor_move()
    if ignored_cursor_moves == 0 then
      return false
    end
    ignored_cursor_moves = ignored_cursor_moves - 1
    return true
  end

  function search.resolve_register(default_register)
    return registers.take_selected() or default_register or registers.last_search_register()
  end

  function search.set_register(register_name, pattern)
    local ok, err = registers.write(register_name, { pattern })
    if not ok then
      if err then
        vim.notify(err, vim.log.levels.ERROR)
      end
      return false
    end

    registers.set_last_search_register(register_name)
    return true
  end

  local function search_match_entry(entry, pattern, direction, line_match_view)
    local buffer = vim.api.nvim_get_current_buf()
    -- searchpos() already skips its starting position. Start on the edge
    -- of the selection so a match in the adjacent cell can still be found.
    local start_pos = direction == "backward" and entry:start_cell() or entry:end_cell()
    local flags = direction == "backward" and "bnw" or "nw"
    state_module.move_cursor_to_pos(start_pos)
    local first = vim.fn.searchpos(pattern, flags)
    if first[1] == 0 then
      return
    end
    local finish
    if line_match_view then
      vim.fn.winrestview(line_match_view)
      finish = line_match_end(buffer, first, pattern)
    else
      finish = pinned_match_end(first, pattern)
    end
    if not finish or finish[1] < first[1] or (finish[1] == first[1] and finish[2] <= first[2]) then
      return
    end

    local first_cell = { first[1], bytecol_to_charcol(buffer, first[1], first[2]) }
    local end_row, end_col = finish[1], finish[2]
    local last_cell = end_col == 1 and { end_row - 1, position.cursor_max_column(buffer, end_row - 1) }
      or { end_row, bytecol_to_charcol(buffer, end_row, end_col - 1) }
    return range_module.from_span_cells(buffer, first_cell, last_cell)
  end

  local function apply_search_match(pattern, direction, config)
    config = config or {}

    local source = config.source_selection or state.current_selection()
    local had_preview = config.had_preview
    if had_preview == nil then
      had_preview = state.preview_active()
    end
    local extend_mode = config.extend_mode
    if extend_mode == nil then
      extend_mode = state.extend_mode_active()
    end
    -- Explicit endpoints and cursor-relative assertions depend on the
    -- original regex start or cursor. Keep their existing single-line lookup.
    local view = vim.fn.winsaveview()
    local line_match_view = (pattern:find("\\z[se]") or pattern:find("%%#") or pattern:sub(-1) == "\\") and view
    local matched = false
    local ok, err = pcall(function()
      for _ = 1, config.count or 1 do
        local match_entry = search_match_entry(source:primary(), pattern, direction, line_match_view)
        if not match_entry then
          if config.no_message ~= true then
            vim.api.nvim_echo({ { "no more matches", "WarningMsg" } }, false, {})
          end
          break
        end

        local entries = { match_entry }
        if extend_mode or had_preview then
          for index, entry in ipairs(source.ranges) do
            if extend_mode or index ~= source.primary_index then
              entries[#entries + 1] = entry
            end
          end
        end
        source = selection_module.new(source.buffer, entries, 1, match_entry)
        matched = true
      end
    end)
    vim.fn.winrestview(view)
    if not ok then
      error(err, 0)
    end

    if matched then
      state.set_preview_selection(source, { sync_history = config.sync_history })
      if not extend_mode then
        state.exit_extend_mode()
      end
    end
    return matched
  end

  local function restore_search_snapshot(session)
    local snapshot = session.snapshot
    suspend_incremental_search_cursor_clear(2)
    state.clear_preview({ keep_extend_mode = true, keep_insert_mode = true })
    if snapshot.extend_mode then
      state.enter_extend_mode()
    else
      state.exit_extend_mode()
    end

    if snapshot.had_preview then
      state.set_preview_selection(snapshot.selection, {
        sync_history = false,
      })
    else
      state_module.move_cursor_to_pos(snapshot.cursor_pos)
    end

    vim.fn.winrestview(session.view)
    vim.cmd.nohlsearch()
  end

  local function apply_incremental_search(session, compiled, confirmed)
    restore_search_snapshot(session)
    if not compiled then
      return false
    end

    local snapshot = session.snapshot
    local ok, matched = pcall(apply_search_match, compiled, session.direction, {
      extend_mode = snapshot.extend_mode,
      had_preview = snapshot.had_preview,
      no_message = true,
      source_selection = snapshot.selection,
      sync_history = confirmed,
    })

    if not ok then
      if confirmed then
        vim.notify(matched, vim.log.levels.ERROR)
      end
      restore_search_snapshot(session)
      return false
    end

    return matched
  end

  local function finish_incremental_search(session, confirmed)
    active_session = nil
    vim.o.incsearch = session.saved_incsearch
    vim.fn.setreg("/", next(session.saved_search_register) and session.saved_search_register or "")

    if not confirmed or session.pattern == "" then
      restore_search_snapshot(session)
      return
    end

    if not search.set_register(session.register_name, session.pattern) then
      restore_search_snapshot(session)
      return
    end

    vim.fn.setreg("/", session.pattern, "v")
    vim.fn.histadd("search", session.pattern)
    vim.cmd.nohlsearch()

    local valid, compiled = pcall(regex.validate, session.pattern)
    if not valid then
      restore_search_snapshot(session)
      return
    end
    opts.push_snapshot(session.snapshot)

    if not apply_incremental_search(session, compiled, true) then
      return
    end

    suspend_incremental_search_cursor_clear(2)
    vim.schedule(function()
      if state.preview_active() then
        state.refresh_preview()
      end
      vim.cmd.nohlsearch()
    end)
  end

  local incremental_search_group = vim.api.nvim_create_augroup("axelcool1234-helix-incremental-search", { clear = true })
  vim.keymap.set("n", finish_incremental_search_key, function()
    local session = active_session
    if session and session.confirmed ~= nil then
      finish_incremental_search(session, session.confirmed)
    end
  end, { silent = true })

  vim.api.nvim_create_autocmd("CmdlineChanged", {
    group = incremental_search_group,
    callback = function()
      local session = active_session
      if not session or vim.fn.getcmdtype() ~= session.cmdtype then
        return
      end

      session.pattern = vim.fn.getcmdline()
      local valid, compiled = pcall(regex.validate, session.pattern)
      apply_incremental_search(session, valid and session.pattern ~= "" and compiled, false)
    end,
  })

  vim.api.nvim_create_autocmd("CmdlineLeave", {
    group = incremental_search_group,
    callback = function()
      local session = active_session
      if not session then
        return
      end
      local event = vim.v.event
      if event.cmdtype ~= session.cmdtype then
        return
      end

      session.pattern = vim.fn.getcmdline()
      -- Native macros can accept Escape. v:char still reports that key.
      session.confirmed = not event.abort and vim.v.char ~= "\027"
      if not event.abort then
        -- Mutate the event in Vimscript. Reading vim.v.event in Lua
        -- returns a copy, so assigning its abort field cannot stop / or ?.
        vim.cmd("let v:event.abort = v:true")
      end

      -- Finish outside the command line's textlock, ahead of queued keys.
      feedkeys(finish_incremental_search_key, "ni")
    end,
  })

  function search.start(direction)
    local cmdtype = direction == "backward" and "?" or "/"
    local register_name = search.resolve_register("/")
    active_session = {
      cmdtype = cmdtype,
      direction = direction,
      snapshot = state.capture_snapshot(),
      pattern = "",
      register_name = register_name,
      saved_incsearch = vim.o.incsearch,
      saved_search_register = vim.fn.getreginfo("/"),
      view = vim.fn.winsaveview(),
    }

    vim.o.incsearch = false
    -- Open the native prompt before the rest of a macro or a burst of input.
    feedkeys(cmdtype, "ni")
  end

  function search.next(direction)
    direction = direction or "forward"
    local register_name = search.resolve_register(registers.last_search_register())
    local pattern = registers.read(register_name)[1]
    if not pattern then
      vim.api.nvim_echo({ { "no previous search", "WarningMsg" } }, false, {})
      return
    end

    apply_search_match(regex.compile(pattern), direction, { count = vim.v.count1 })
  end

  local function echo_search_register_set(register_name, pattern)
    vim.api.nvim_echo({ { string.format("register '%s' set to '%s'", register_name, pattern), "ModeMsg" } }, false, {})
  end

  function search.from_selection(detect_word_boundaries)
    local register_name = search.resolve_register("/")
    local source = state.current_selection()
    local fragments = {}
    local seen = {}

    for _, entry in ipairs(source.ranges) do
      local fragment = selection_search_fragment(source.buffer, entry, detect_word_boundaries)
      if fragment and not seen[fragment] then
        seen[fragment] = true
        fragments[#fragments + 1] = fragment
      end
    end

    if #fragments == 0 then
      return
    end

    local pattern = table.concat(fragments, "|")
    if search.set_register(register_name, pattern) then
      echo_search_register_set(register_name, pattern)
    end
  end

  return search
end

return M
