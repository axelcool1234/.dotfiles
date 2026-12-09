local M = {}

function M.new(state, motion, jumplist)
  local commands = {}

  function commands.push_if_moved(before, reason)
    if state.matches_snapshot(before) then
      return false
    end
    return jumplist.push_snapshot(before, reason)
  end

  local function jump(move, reason)
    return function()
      local before = state.capture_snapshot()
      move()
      commands.push_if_moved(before, reason)
    end
  end

  commands.goto_last_line = jump(motion.goto_last_line, "goto-last-line")
  commands.goto_file_start = jump(motion.goto_file_start, "goto-file-start")
  commands.goto_column = jump(motion.goto_column, "goto-column")
  commands.goto_last_modification = jump(motion.normal("g;"), "last-modification")

  local goto_line = jump(motion.goto_line, "goto-line")
  function commands.goto_line()
    if vim.v.count > 0 then
      goto_line()
    end
  end

  function commands.save()
    if jumplist.push_current("manual") then
      vim.api.nvim_echo({ { "selection saved to jumplist", "ModeMsg" } }, false, {})
    end
  end

  function commands.prepare(reason)
    local snapshot = state.capture_snapshot()
    local win = vim.api.nvim_get_current_win()
    local committed = false

    return function(target_win)
      if committed then
        return false
      end
      committed = true
      return jumplist.push_snapshot(snapshot, reason, target_win or win)
    end
  end

  function commands.backward()
    jumplist.jump_backward(vim.v.count1)
  end

  function commands.forward()
    jumplist.jump_forward(vim.v.count1)
  end

  function commands.jump_to(index)
    jumplist.jump_to(index)
  end

  return commands
end

return M
