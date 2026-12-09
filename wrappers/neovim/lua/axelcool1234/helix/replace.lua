local paste = require("axelcool1234.helix.paste")
local state_module = require("axelcool1234.helix.state")
local transaction = require("axelcool1234.helix.transaction")

local M = {}

local function replacement_char(key)
  if key == "\r" or key == "\n" then
    return "\n"
  end
  if key == "\t" or (key and not key:match("^%c") and vim.fn.strchars(key) == 1) then
    return key
  end
end

function M.new(state, history, registers, getchar)
  local function apply(source, edit, preview)
    if edit then
      local scope = history.undo_scope(source)
      state.clear_preview()
      local updated = edit:apply().selection
      if preview then
        state.set_preview_selection(updated, { sync_history = false })
      else
        state_module.move_cursor_to_pos(updated:primary():cursor())
      end
      scope.commit_now()
    end
    state.exit_extend_mode()
  end

  return {
    char = function()
      local replacement = replacement_char(getchar())
      if not replacement then
        return
      end

      local preview = state.preview_selection()
      local source = preview or state.current_selection()
      local edit = transaction.replace_selection(source, function(range)
        if not range:is_empty() then
          return replacement:rep(range:grapheme_count())
        end
      end)
      apply(source, edit, preview ~= nil)
    end,
    yank = function(register)
      local source = state.current_selection():select_cursor_cells()
      local values = registers.read(register or registers.take_selected())
      local replacements = paste.expand(vim.tbl_map(paste.normalize_newlines, values), source:len(), vim.v.count1)
      -- Zero-width regex matches can be intentional insertion targets.
      local edit = transaction.replace_selection(source, function(_, index)
        return replacements[index]
      end)
      apply(source, edit, true)
    end,
  }
end

return M
