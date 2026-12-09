local position = require("axelcool1234.helix.position")
local range_module = require("axelcool1234.helix.range")
local state_module = require("axelcool1234.helix.state")
local transaction = require("axelcool1234.helix.transaction")

local M = {}

local function delete_ranges(selection)
  local edit = transaction.new(selection.buffer):track_selection(selection)
  for _, range in ipairs(selection.ranges) do
    edit:replace(range, "")
  end
  return edit:apply().selection
end

local function collapse_after_delete(selection)
  return delete_ranges(selection):transform(function(range)
    return range_module.cursor_cell(selection.buffer, range:start_cell())
  end)
end

local function echo_yank(count, register)
  local label = count == 1 and "selection" or "selections"
  local message = ("yanked %d %s to register %s"):format(count, label, register or '"')
  vim.api.nvim_echo({ { message, "ModeMsg" } }, false, {})
end

function M.new(state, history, registers, insert)
  local function write(register, texts)
    local ok, err = registers.write(register, texts)
    if not ok and err then
      vim.notify(err, vim.log.levels.ERROR)
    end
    return ok
  end

  local function save_before_edit(selection, register)
    return register == "_" or write(register, selection:texts())
  end

  return {
    change = function(register)
      register = register or registers.take_selected()
      local preview = state.preview_selection()
      local selection = preview or state.current_selection()
      if not save_before_edit(selection, register) then
        return
      end

      local scope = history.undo_scope(selection)
      if preview then
        state.clear_preview()
      end
      local collapsed = collapse_after_delete(selection)
      state.set_preview_selection(collapsed, { sync_history = false })
      insert.start(collapsed, { lifecycle = scope.lifecycle(true), track_endpoint = true })
    end,
    delete = function(register)
      register = register or registers.take_selected()
      local preview = state.preview_selection()
      local selection = preview or state.current_selection()
      if not save_before_edit(selection, register) then
        return
      end

      local scope = history.undo_scope(selection)
      if preview then
        state.clear_preview()
        state.set_preview_selection(collapse_after_delete(selection))
      else
        local pos = state_module.current_pos_1indexed()
        if position.is_newline_pos(selection.buffer, pos) then
          delete_ranges(selection)
          state_module.move_cursor_to_pos(pos)
        else
          vim.cmd.normal({ args = { "x" }, bang = true })
        end
      end
      scope.commit_now()
    end,
    yank = function(register)
      register = register or registers.take_selected()
      local selection = state.current_selection()
      if write(register, selection:texts()) then
        echo_yank(selection:len(), register)
        if state.extend_mode_active() then
          state.exit_extend_mode()
        end
      end
    end,
    yank_primary = function(register)
      register = register or registers.take_selected()
      if write(register, { state.primary_range():text() }) then
        echo_yank(1, register)
      end
    end,
  }
end

return M
