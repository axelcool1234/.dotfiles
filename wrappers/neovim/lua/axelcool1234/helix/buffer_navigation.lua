local M = {}

function M.new(opts)
  local views = {}
  local changed = {}
  local navigation = {}

  local function mark_changed(_, buffer)
    changed[buffer] = true
    -- One change is enough until a view replaces this buffer.
    return true
  end

  local function unwatch(_, buffer)
    changed[buffer] = nil
  end

  local function watch(buffer)
    if changed[buffer] == nil and vim.api.nvim_buf_attach(buffer, false, {
      on_lines = mark_changed,
      on_detach = unwatch,
    }) then
      changed[buffer] = false
    end
  end

  local function observe()
    local win = vim.api.nvim_get_current_win()
    local buffer = vim.api.nvim_get_current_buf()
    watch(buffer)
    local view = views[win]
    if not view then
      view = { modified = {} }
      views[win] = view
    end

    local previous = view.buffer
    -- BufEnter also runs when focus moves to a different window. Consume a
    -- buffer's edit only when this window has actually replaced it.
    if previous and previous ~= buffer and changed[previous] then
      if view.modified[1] ~= previous then
        view.modified = { previous, view.modified[1] }
      end
      changed[previous] = nil
      watch(previous)
    end
    view.buffer = buffer
    return view
  end

  local function can_switch(buffer, current)
    return buffer and buffer ~= current and vim.api.nvim_buf_is_valid(buffer)
  end

  local function switch(buffer, reason)
    local before = opts.capture()
    vim.cmd.buffer({ args = { tostring(buffer) } })
    opts.push_if_moved(before, reason)
  end

  function navigation.goto_last_accessed()
    local alternate = vim.fn.bufnr("#")
    if alternate > 0 and can_switch(alternate, vim.api.nvim_get_current_buf()) then
      switch(alternate, "last-accessed-file")
    else
      vim.notify("no last accessed buffer", vim.log.levels.WARN)
    end
  end

  function navigation.goto_last_modified()
    local view = observe()
    for _, buffer in ipairs(view.modified) do
      if can_switch(buffer, view.buffer) then
        switch(buffer, "last-modified-file")
        return
      end
    end
    vim.notify("no last modified buffer", vim.log.levels.WARN)
  end

  function navigation.clone_view(source_win, target_win)
    local source = views[source_win]
    views[target_win] = {
      buffer = vim.api.nvim_win_get_buf(target_win),
      modified = source and vim.list_slice(source.modified) or {},
    }
  end

  function navigation.attach(group)
    observe()
    vim.api.nvim_create_autocmd("BufEnter", {
      group = group,
      callback = function()
        observe()
      end,
    })
    vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
      group = group,
      callback = function(args)
        changed[args.buf] = nil
        for _, view in pairs(views) do
          if view.buffer == args.buf then
            view.buffer = nil
          end
          if view.modified[1] == args.buf then
            view.modified = { view.modified[2] }
          elseif view.modified[2] == args.buf then
            view.modified[2] = nil
          end
        end
      end,
    })
    vim.api.nvim_create_autocmd("WinClosed", {
      group = group,
      callback = function(args)
        views[tonumber(args.match)] = nil
      end,
    })
  end

  return navigation
end

return M
