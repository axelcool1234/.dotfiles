local M = {}

local opposites = {
  forward = "backward",
  backward = "forward",
  first = "last",
  last = "first",
  next = "prev",
  prev = "next",
  f = "F",
  F = "f",
  t = "T",
  T = "t",
}

function M.opposite(direction)
  return opposites[direction] or direction
end

function M.new()
  local repeat_motion = {}
  local last
  local replaying = false

  local function remember(forward, reverse, counted)
    if not replaying then
      last = { forward = forward, reverse = reverse or forward, counted = counted }
    end
  end

  function repeat_motion.remember(forward, reverse)
    remember(forward, reverse, false)
  end

  function repeat_motion.remember_counted(forward, reverse)
    remember(forward, reverse, true)
  end

  function repeat_motion.replay(reverse)
    if not last then
      return
    end

    local motion = reverse and last.reverse or last.forward
    local count = vim.v.count1
    local was_replaying = replaying
    replaying = true
    local ok, err = xpcall(function()
      if last.counted then
        motion(count)
      else
        for _ = 1, count do
          motion()
        end
      end
    end, debug.traceback)
    replaying = was_replaying
    if not ok then
      error(err, 0)
    end
  end

  return repeat_motion
end

return M
