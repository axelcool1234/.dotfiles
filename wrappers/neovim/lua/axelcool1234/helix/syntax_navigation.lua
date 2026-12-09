local repeat_module = require("axelcool1234.helix.repeat_motion")

local M = {}

function M.new(opts)
  local match = opts.match
  local repeat_motion = opts.repeat_motion

  local function directional_jump(move, reason)
    return function(direction)
      local before = opts.capture()
      local count = vim.v.count1
      repeat_motion.remember(function()
        move(direction, count)
      end, function()
        move(repeat_module.opposite(direction), count)
      end)
      move(direction, count)
      opts.push_if_moved(before, reason)
    end
  end

  local function goto_textobject(object, direction)
    local before = opts.capture()
    local count = vim.v.count1
    repeat_motion.remember_counted(function(repetitions)
      match.goto_textobject(object, direction, count, repetitions)
    end, function(repetitions)
      match.goto_textobject(object, repeat_module.opposite(direction), count, repetitions)
    end)
    match.goto_textobject(object, direction, count)
    opts.push_if_moved(before, "textobject")
  end

  return {
    goto_textobject = goto_textobject,
    goto_sibling = directional_jump(match.goto_treesitter_sibling, "treesitter-sibling"),
    goto_sibling_edge = directional_jump(match.goto_treesitter_sibling_edge, "treesitter-sibling-edge"),
    goto_child = directional_jump(match.goto_treesitter_child, "treesitter-child"),
  }
end

return M
