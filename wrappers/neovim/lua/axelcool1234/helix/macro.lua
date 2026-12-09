local M = {}
local transport_register = "z"

local function native_register(target)
  -- Native uppercase names append. Helix gives each spelling its own slot.
  return target:match("^[%w]$") and target:lower() or transport_register
end

local function save_register(name)
  local info = vim.fn.getreginfo(name)
  -- A command inside the macro may change the unnamed register's target.
  info.isunnamed = nil
  return info
end

function M.new(registers, refresh_statusline)
  local macro = {}
  local recording_target
  local recorded = {}
  local replaying = {}

  local function set_recording_target(target)
    recording_target = target
    vim.g.helix_macro_recording_register = target
    refresh_statusline()
  end

  vim.api.nvim_create_autocmd("RecordingLeave", {
    group = vim.api.nvim_create_augroup("axelcool1234-helix-macro", { clear = true }),
    callback = function()
      if recording_target then
        -- A native stop can also come from outside the Helix mapping.
        set_recording_target(nil)
      end
    end,
  })

  function macro.record(from_mapping)
    if not recording_target then
      if vim.fn.reg_recording() == "" then
        local target = registers.take_selected() or "@"
        local name = native_register(target)
        vim.cmd.normal({ args = { "q" .. name }, bang = true })
        if vim.fn.reg_recording() == name then
          set_recording_target(target)
        end
      end
      return
    end

    local target = recording_target
    local name = native_register(target)
    -- Neovim writes the recording when it stops. Preserve any register
    -- changes made while the recording was active.
    local saved = save_register(name)
    vim.cmd.normal({ args = { "q" }, bang = true })
    if vim.fn.reg_recording() ~= "" then
      return
    end
    local keys = vim.fn.getreg(name)
    vim.fn.setreg(name, saved)
    if recording_target then
      set_recording_target(nil)
    end
    -- The mapped stop key is present in the native recording. A direct
    -- call has no stop key to strip, even if the last key was a literal Q.
    if from_mapping and keys:sub(-1) == "Q" then
      keys = keys:sub(1, -2)
    end

    local ok, err = registers.write(target, { keys })
    if not ok then
      if err then
        vim.notify(err, vim.log.levels.ERROR)
      end
      return
    end
    recorded[target] = keys
    vim.api.nvim_echo({ { string.format("Recorded to register [%s]", target), "ModeMsg" } }, true, {})
  end

  function macro.replay()
    local target = registers.take_selected() or "@"
    if replaying[target] then
      vim.notify(string.format("Cannot replay from register [%s] because already replaying from same register", target), vim.log.levels.WARN)
      return
    end

    local values = registers.read(target)
    if #values ~= 1 then
      vim.notify(string.format("Register [%s] empty", target), vim.log.levels.WARN)
      return
    end

    local keys = values[1]
    local saved = save_register(transport_register)
    vim.fn.setreg(transport_register, keys, "v")
    replaying[target] = true
    local from_recording = recorded[target] == keys
    local count = vim.v.count1
    if from_recording then
      vim.fn.inputsave()
    end
    local ok, err = xpcall(function()
      if from_recording then
        -- Run recorded input through Neovim's counted macro command so
        -- inserts can cascade, with any outer input queue saved.
        vim.api.nvim_feedkeys(tostring(count) .. "@" .. transport_register, "nx!", false)
      else
        -- An arbitrary register can end mid-command. Bound each repetition
        -- so its unfinished keys cannot consume the next repetition.
        for _ = 1, count do
          vim.cmd.normal({ args = { "@" .. transport_register }, bang = true })
        end
      end
    end, debug.traceback)
    if from_recording then
      vim.fn.inputrestore()
    end
    replaying[target] = nil
    vim.fn.setreg(transport_register, saved)
    if not ok then
      error(err)
    end
  end

  function macro.is_replaying()
    return next(replaying) ~= nil
  end

  return macro
end

return M
