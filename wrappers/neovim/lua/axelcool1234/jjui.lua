local M = {}
local kitty_colors = require("axelcool1234.kitty_colors")
local color_namespace = vim.api.nvim_create_namespace("axelcool1234.jjui")

local session

local function has_command(command)
  if vim.fn.executable(command) == 1 then
    return true
  end

  vim.notify(command .. " is not available in PATH", vim.log.levels.WARN)
  return false
end

local function valid_tab(tabpage)
  return tabpage ~= nil and vim.api.nvim_tabpage_is_valid(tabpage)
end

local function valid_buf(buffer)
  return buffer ~= nil and vim.api.nvim_buf_is_valid(buffer) and vim.api.nvim_buf_is_loaded(buffer)
end

local function ensure_servername()
  if vim.v.servername ~= nil and vim.v.servername ~= "" then
    return vim.v.servername
  end

  return vim.fn.serverstart(vim.fs.joinpath(vim.fn.stdpath("run"), "jjui.sock"))
end

local function cleanup_session(active)
  if session ~= active then
    return
  end
  session = nil

  if valid_tab(active.tabpage) then
    pcall(vim.cmd.tabclose, { args = { tostring(vim.api.nvim_tabpage_get_number(active.tabpage)) }, bang = true })
  end

  if valid_buf(active.term_buf) then
    vim.api.nvim_buf_delete(active.term_buf, { force = true })
  end

  if valid_tab(active.origin_tab) then
    vim.api.nvim_set_current_tabpage(active.origin_tab)
  end
end

function M.open_target(path, line)
  if path == nil or path == "" then
    vim.notify("jjui did not provide a file to open", vim.log.levels.WARN)
    return
  end

  vim.schedule(function()
    local active = session
    local origin_tab = active and active.origin_tab

    if valid_tab(origin_tab) then
      vim.api.nvim_set_current_tabpage(origin_tab)
    end

    vim.cmd("drop " .. vim.fn.fnameescape(path))

    local target_line = tonumber(line)
    if target_line ~= nil and target_line > 0 then
      local last_line = vim.api.nvim_buf_line_count(0)
      vim.api.nvim_win_set_cursor(0, { math.min(target_line, last_line), 0 })
      vim.cmd("normal! zz")
    end

    if active then
      cleanup_session(active)
    end
    vim.cmd("checktime")
  end)
end

function M.open()
  if session and valid_tab(session.tabpage) then
    vim.api.nvim_set_current_tabpage(session.tabpage)
    if session.job then
      vim.cmd.startinsert()
    end
    return
  end

  if not has_command("jjui") then
    return
  end

  vim.cmd("silent! writeall")

  local origin_tab = vim.api.nvim_get_current_tabpage()
  vim.cmd("tabnew")
  local active = {
    origin_tab = origin_tab,
    tabpage = vim.api.nvim_get_current_tabpage(),
    term_buf = vim.api.nvim_get_current_buf(),
    cwd = vim.fn.getcwd(),
  }
  session = active
  vim.bo[active.term_buf].bufhidden = "wipe"
  vim.bo[active.term_buf].buflisted = false

  local task = vim.async.run(kitty_colors.get_async)
  local cancel = vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = active.term_buf,
    once = true,
    callback = function()
      if session == active then
        session = nil
      end
      task:close()
    end,
  })
  task:on_complete(vim.schedule_wrap(function(_, colors)
    if session ~= active or not valid_tab(active.tabpage) then
      return
    end
    vim.api.nvim_del_autocmd(cancel)
    local win = vim.iter(vim.api.nvim_tabpage_list_wins(active.tabpage)):find(function(candidate)
      return vim.api.nvim_win_get_buf(candidate) == active.term_buf
    end)
    if not win then
      cleanup_session(active)
      return
    end
    if colors then
      kitty_colors.apply_palette(active.term_buf, colors)
      vim.api.nvim_set_hl(color_namespace, "Normal", { fg = colors.foreground, bg = colors.background })
      vim.api.nvim_set_hl(color_namespace, "NormalNC", { link = "Normal" })
      vim.api.nvim_win_set_hl_ns(win, color_namespace)
    end

    active.job = vim.api.nvim_win_call(win, function()
      return vim.fn.jobstart({ "jjui" }, {
        term = true,
        cwd = active.cwd,
        env = {
          JJUI_NVIM_SERVER = ensure_servername(),
          JJUI_NVIM_PROGPATH = vim.v.progpath,
        },
        on_exit = vim.schedule_wrap(function()
          cleanup_session(active)
          vim.cmd.checktime()
        end),
      })
    end)
    if active.job <= 0 then
      cleanup_session(active)
    elseif vim.api.nvim_get_current_win() == win then
      vim.cmd.startinsert()
    end
  end))
end

return M
