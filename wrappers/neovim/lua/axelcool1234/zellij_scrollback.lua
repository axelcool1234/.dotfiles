local function rgb_component(hex)
  return math.floor(tonumber(hex, 16) * 255 / (16 ^ #hex - 1) + 0.5)
end

local function read_terminal_palette(render)
  local palette = {}
  if #vim.api.nvim_list_uis() == 0 then
    render(palette)
    return
  end

  local listener
  local function finish()
    if listener then
      vim.api.nvim_del_autocmd(listener)
      listener = nil
      vim.schedule(function()
        render(palette)
      end)
    end
  end

  listener = vim.api.nvim_create_autocmd("TermResponse", {
    callback = function(event)
      local response = event.data.sequence
      local index, r, g, b = response:match("^\27%]4;(%d+);rgb:(%x+)/(%x+)/(%x+)")
      local slot = tonumber(index)
      if slot and slot > 15 then
        return
      end
      if not slot then
        local code
        code, r, g, b = response:match("^\27%](1[01]);rgb:(%x+)/(%x+)/(%x+)")
        if not code then
          return
        end
        slot = code == "10" and "fg" or "bg"
      end
      if math.max(#r, #g, #b) > 4 then
        return
      end

      palette[slot] = ("#%02x%02x%02x"):format(rgb_component(r), rgb_component(g), rgb_component(b))
      if vim.tbl_count(palette) == 18 then
        finish()
      end
    end,
  })

  -- Read the pane's current defaults and 16 ANSI slots before TermOpen.
  -- Keep the editor usable if an attached terminal ignores a query.
  local queries = { "\27]10;?\27\\", "\27]11;?\27\\" }
  for index = 0, 15 do
    queries[#queries + 1] = ("\27]4;%d;?\27\\"):format(index)
  end
  vim.api.nvim_ui_send(table.concat(queries))
  vim.defer_fn(finish, 200)
end

local function apply_window_colors(buf, palette)
  local win = vim.fn.bufwinid(buf)
  if win == -1 or not (palette.fg or palette.bg) then
    return
  end

  local ns = vim.api.nvim_create_namespace("ZellijScrollbackColors")
  local previous = vim.api.nvim_get_hl_ns({ winid = win })
  for _, group in ipairs({ "Normal", "NormalNC" }) do
    local hl = vim.api.nvim_get_hl(0, { name = group, link = false })
    hl.fg = palette.fg or hl.fg
    hl.bg = palette.bg or hl.bg
    vim.api.nvim_set_hl(ns, group, hl)
  end
  vim.api.nvim_win_set_hl_ns(win, ns)
  vim.api.nvim_create_autocmd("BufWinLeave", {
    buffer = buf,
    once = true,
    callback = function()
      if vim.api.nvim_win_is_valid(win) then
        vim.api.nvim_win_set_hl_ns(win, previous)
      end
    end,
  })
end

local function mark_starting_line(buf, lines, line)
  local win = vim.fn.bufwinid(buf)
  if win == -1 then
    return
  end

  -- Zellij opens the dump with +<line>. Mark that logical line before the
  -- terminal replays the dump so Neovim can find its rendered row after wrapping.
  line = math.min(line or vim.api.nvim_win_get_cursor(win)[1], #lines)
  -- The export can start with an empty row or an ANSI reset by itself. Resolve
  -- the original line before dropping that row to keep the same cursor anchor.
  if #lines > 1 and lines[1]:gsub("\27%[0?m", "") == "" then
    table.remove(lines, 1)
    line = math.max(1, line - 1)
  end
  local marker = "\27]777;zellij-scrollback-cursor"
  vim.api.nvim_create_autocmd("TermRequest", {
    buffer = buf,
    callback = function(event)
      if event.data.sequence ~= marker then
        return
      end
      if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == buf then
        local row = math.max(1, math.min(event.data.cursor[1], vim.api.nvim_buf_line_count(buf)))
        vim.api.nvim_win_set_cursor(win, { row, 0 })
      end
      return true
    end,
  })
  lines[line] = marker .. "\27\\" .. lines[line]
end

local function render_scrollback(buf, lines, ending, palette, line)
  if not vim.api.nvim_buf_is_loaded(buf) or vim.bo[buf].buftype ~= "" then
    return
  end
  for index = 0, 15 do
    if palette[index] then
      vim.b[buf]["terminal_color_" .. index] = palette[index]
    end
  end
  vim.bo[buf].scrollback = math.min(1000000, math.max(vim.bo[buf].scrollback, #lines))
  mark_starting_line(buf, lines, line)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, {})
  -- This terminal replays history. Drop typed input instead of echoing it
  -- into the capture when someone enters Terminal mode.
  local terminal = vim.api.nvim_open_term(buf, { on_input = function() end })
  vim.keymap.set("t", "<Esc>", "<C-\\><C-n>", {
    buffer = buf,
    desc = "Return to Normal mode in scrollback",
  })
  apply_window_colors(buf, palette)
  vim.api.nvim_chan_send(terminal, table.concat(lines, "\n") .. ending)
end

local group = vim.api.nvim_create_augroup("ZellijScrollback", { clear = true })

local function open_command_scrollback(path, offset)
  local draft = vim.api.nvim_get_current_buf()
  local history_win = vim.api.nvim_get_current_win()
  local options = vim.bo[draft]
  options.fixendofline = false
  options.swapfile = false
  options.undofile = false
  options.bufhidden = "hide"
  options.buflisted = false
  if options.endofline and vim.fn.getfsize(vim.api.nvim_buf_get_name(draft)) > 0 then
    -- Represent an existing final newline as an editable empty row.
    vim.api.nvim_buf_set_lines(draft, -1, -1, false, { "" })
  end
  -- Neovim also marks a zero-byte file as having an end-of-line. Clear that
  -- flag so writing a command from an empty draft doesn't add a newline.
  options.endofline = false
  options.modified = false

  -- Nushell supplies a byte offset, including the newlines of a multiline
  -- draft. Allow the caret just after the last character as at the prompt.
  local draft_cursor
  for row, line in ipairs(vim.api.nvim_buf_get_lines(draft, 0, -1, false)) do
    if offset <= #line then
      draft_cursor = { row, offset }
      break
    end
    offset = offset - #line - 1
  end

  local lines = vim.fn.readfile(path, "b")
  local last = #lines
  while last > 1 and not lines[last]:gsub("\27%[[%d;:]*m", ""):find("%S") do
    last = last - 1
  end
  if last == 0 then
    return
  end

  -- Show the replay first. The live draft stays in a hidden file buffer until
  -- the user asks to insert, so moving through the replay is ordinary navigation.
  local history = vim.api.nvim_create_buf(false, false)
  vim.bo[history].bufhidden = "wipe"
  vim.api.nvim_win_set_buf(history_win, history)

  local draft_win
  local function edit_draft()
    if draft_win and vim.api.nvim_win_is_valid(draft_win) and vim.api.nvim_win_get_buf(draft_win) == draft then
      vim.api.nvim_set_current_win(draft_win)
    else
      local win = vim.api.nvim_get_current_win()
      local opened, split = pcall(vim.api.nvim_open_win, draft, true, {
        win = win,
        split = "below",
        height = math.max(1, math.floor(vim.api.nvim_win_get_height(win) / 3)),
      })
      -- In a very short pane, give the draft the whole window if it cannot split.
      draft_win = opened and split or win
      if not opened then
        vim.api.nvim_win_set_buf(draft_win, draft)
      end
      vim.wo[draft_win].winbar = " Nushell command "
      vim.wo[draft_win].virtualedit = "onemore"
      if draft_cursor then
        vim.api.nvim_win_set_cursor(draft_win, draft_cursor)
        draft_cursor = nil
      end
    end
    vim.cmd.startinsert()
  end

  for _, key in ipairs({ "i", "a" }) do
    vim.keymap.set("n", key, edit_draft, { buffer = history, desc = "Edit Nushell draft" })
  end

  vim.api.nvim_create_autocmd("QuitPre", {
    group = group,
    buffer = draft,
    callback = function()
      -- :wq writes the draft before QuitPre. Close the companion replay so
      -- Neovim exits and Nushell can read the saved command.
      if not vim.bo[draft].modified and #vim.api.nvim_list_wins() == 2
        and draft_win ~= history_win and vim.api.nvim_win_is_valid(history_win)
        and vim.api.nvim_win_get_buf(history_win) == history then
        vim.api.nvim_win_close(history_win, true)
      end
    end,
  })

  read_terminal_palette(function(palette)
    render_scrollback(history, lines, "", palette, last)
  end)
end

if vim.env.DOTFILES_ZELLIJ_COMMAND_SCROLLBACK then
  local path = vim.env.DOTFILES_ZELLIJ_COMMAND_SCROLLBACK
  local offset = tonumber(vim.env.DOTFILES_ZELLIJ_COMMAND_OFFSET) or 0
  -- Limit these variables to the editor launched for this draft.
  vim.env.DOTFILES_ZELLIJ_COMMAND_SCROLLBACK = nil
  vim.env.DOTFILES_ZELLIJ_COMMAND_OFFSET = nil
  vim.api.nvim_create_autocmd("VimEnter", {
    group = group,
    once = true,
    callback = function()
      open_command_scrollback(path, offset)
    end,
  })
end

vim.api.nvim_create_autocmd("BufReadPost", {
  group = group,
  pattern = "*.dump",
  desc = "Render ANSI colors in Zellij scrollback exports",
  callback = function(event)
    local buf = event.buf
    local path = vim.api.nvim_buf_get_name(buf)
    -- Zellij writes its in-place scrollback editor a private UUID-named dump.
    local id = vim.fs.basename(path):match("^(%x+%-%x+%-4%x+%-[89ab]%x+%-%x+)%.dump$")
    local temp_dir = vim.uv.fs_realpath(vim.env.TMPDIR or "/tmp")
    if not id or #id ~= 36 or not temp_dir or vim.uv.fs_realpath(vim.fs.dirname(path)) ~= temp_dir then
      return
    end

    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    for _, line in ipairs(lines) do
      if line:find("\27%[[%d;:]*m") then
        local options = vim.bo[buf]
        local ending = (options.endofline or (not options.binary and options.fixendofline)) and "\n" or ""
        -- Hold the raw dump in memory until the terminal is ready. Keep its
        -- line numbers so the +<line> argument still selects the right row.
        options.undolevels = -1
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.tbl_map(function()
          return ""
        end, lines))
        options.modified = false

        -- Wait for the window dimensions and Zellij's startup line number.
        vim.schedule(function()
          read_terminal_palette(function(palette)
            render_scrollback(buf, lines, ending, palette)
          end)
        end)
        return
      end
    end
  end,
})
