local position = require("axelcool1234.helix.position")
local range = require("axelcool1234.helix.range")
local state_module = require("axelcool1234.helix.state")
local transaction = require("axelcool1234.helix.transaction")
local trim = require("axelcool1234.helix.trim")

local M = {}

local function nonblank_ranges(buffer, ranges, last_row)
  local nonblank = {}
  for _, span in ipairs(ranges) do
    local run
    local lines = vim.api.nvim_buf_get_lines(buffer, span.start_row - 1, math.min(span.end_row, last_row), false)
    for index, text in ipairs(lines) do
      local row = span.start_row + index - 1
      if trim.is_blank(text) then
        run = nil
      elseif run then
        run.end_row = row
      else
        run = { start_row = row, end_row = row }
        nonblank[#nonblank + 1] = run
      end
    end
  end
  return nonblank
end

function M.new(state, history)
  local layout = {}

  function layout.shift(right, count)
    local preview = state.preview_selection()
    local source = preview or state.current_selection()
    local buffer = source.buffer
    local ranges = range.line_ranges(source.ranges)
    local last_row = position.line_count(buffer)
    if right then
      ranges = nonblank_ranges(buffer, ranges, last_row)
    end
    if not ranges[1] or ranges[1].start_row > last_row then
      state.exit_extend_mode()
      return
    end

    local change = history.undo_scope(source)
    local tracker = transaction.track_selection(source, { affinity = right and "inside" or "after", point_affinity = "after" })
    if preview then
      state.clear_preview({ keep_extend_mode = true })
    end

    local turns = 1
    local levels = count
    -- Each step can preserve whitespace written by the previous step.
    if right and vim.bo[buffer].preserveindent and not vim.bo[buffer].expandtab then
      turns, levels = count, 1
    end
    -- Ex mirrors the shift operators in a right-to-left window.
    local operator = ((right ~= vim.wo.rightleft) and ">" or "<"):rep(levels)
    local ok, err = pcall(function()
      for _ = 1, turns do
        for index = #ranges, 1, -1 do
          local rows = ranges[index]
          if rows.start_row <= last_row then
            vim.cmd(("keepjumps %d,%d%s"):format(rows.start_row, math.min(rows.end_row, last_row), operator))
          end
        end
      end
    end)

    local updated = tracker:resolve_selection()
    if preview then
      state.set_preview_selection(updated, { sync_history = false })
    else
      state_module.move_cursor_to_pos(updated:primary():cursor())
    end
    state.exit_extend_mode()
    change.commit_now()
    if not ok then
      error(err)
    end
  end

  return layout
end

return M
