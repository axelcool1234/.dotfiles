local position = require("axelcool1234.helix.position")
local ranges = require("axelcool1234.helix.range")
local selections = require("axelcool1234.helix.selection")
local state_module = require("axelcool1234.helix.state")
local vertical = require("axelcool1234.helix.vertical_selection")

local M = {}

function M.new(state)
  local commands = {}
  local current_selection = state.current_selection
  local preview_selection = state.preview_selection
  local publish = state.set_preview_selection

  function commands.trim()
    local source = preview_selection()
    if not source then
      return
    end
    local trimmed = source:trim()
    if not trimmed then
      local cursor = ranges.cursor_cell(source.buffer, source:primary():cursor())
      trimmed = selections.single(source.buffer, cursor)
    end
    publish(trimmed)
  end

  function commands.keep_primary_or_cursor()
    local primary = state.preview_primary_range()
    if primary then
      state.clear_preview()
      state_module.move_cursor_to_pos(primary:cursor())
    end
  end

  function commands.flip()
    publish(current_selection():transform(function(entry)
      if entry:is_empty() then
        return entry
      end
      return entry:as_selection():reversed()
    end))
  end

  function commands.ensure_forward()
    local source = preview_selection()
    if not source then
      state_module.move_cursor_to_pos(state.primary_range():cursor())
      return
    end
    publish(source:forward())
  end

  function commands.collapse()
    local source = preview_selection()
    if source then
      publish(source:transform(function(entry)
        return ranges.cursor_cell(source.buffer, entry:cursor())
      end))
    end
    local primary = state.primary_range()
    state_module.set_native_goal_column(position.display_col(vim.api.nvim_get_current_buf(), primary:cursor()))
  end

  function commands.whole_buffer()
    local buffer = vim.api.nvim_get_current_buf()
    local keep_select_mode = state.extend_mode_active()
    publish(selections.single(buffer, ranges.full_lines(buffer, 1, position.line_count(buffer))))
    if not keep_select_mode then
      state.exit_extend_mode()
    end
  end

  function commands.extend_line()
    publish(vertical.extend(current_selection(), vim.v.count1))
    if not state.extend_mode_active() then
      state.exit_extend_mode()
    end
  end

  function commands.copy_adjacent_line(delta, count_override)
    local source = current_selection()
    local cloned = vertical.copy(source, delta, count_override or vim.v.count1)
    if cloned then
      publish(cloned)
    else
      -- Helix clears the desired column even if no selection could be copied.
      state_module.move_cursor_to_pos(source:primary():cursor())
    end
  end

  function commands.split_by_line()
    local source = preview_selection()
    if source then
      publish(vertical.split(source))
    end
  end

  function commands.extend_to_line_bounds()
    publish(vertical.extend_to_bounds(current_selection()))
  end

  function commands.shrink_to_line_bounds()
    publish(vertical.shrink_to_bounds(current_selection()))
  end

  function commands.merge(consecutive)
    local source = preview_selection()
    if source then
      publish(source:merge(consecutive))
    end
  end

  function commands.remove_primary()
    local source = preview_selection()
    if not source or source:len() <= 1 then
      vim.notify("no selections remaining", vim.log.levels.WARN)
      return
    end
    publish(source:remove(source.primary_index))
  end

  function commands.toggle_select_mode()
    if state.extend_mode_active() then
      state.exit_extend_mode()
      return
    end

    state.enter_extend_mode()
    publish(current_selection(), { keep_cursor = true })
  end

  return commands
end

return M
