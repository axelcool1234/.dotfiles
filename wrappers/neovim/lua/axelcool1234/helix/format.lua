local state_module = require("axelcool1234.helix.state")
local transaction_module = require("axelcool1234.helix.transaction")

local M = {}
local format_method = "textDocument/rangeFormatting"

local function await_format(client, buffer, params)
  return vim.async.await(function(done)
    local answered = false
    local sent, request_id = client:request(format_method, params, function(err, edits)
      answered = true
      done(err, edits)
    end, buffer)
    if not sent then
      done({ message = "could not send format request" })
    end
    return {
      close = function(_, closed)
        if not answered and request_id then
          client:cancel_request(request_id)
        end
        closed()
      end,
    }
  end)
end

function M.new(opts)
  local state, history = opts.state, opts.history
  local tasks = {}
  local formatter = {}

  function formatter.cancel(buffer)
    local task = tasks[buffer]
    if task then
      tasks[buffer] = nil
      task:close()
    end
  end

  local function apply_format(snapshot, apply_edits)
    local tracker = transaction_module.track_selection(snapshot.selection, { affinity = "after" })
    local transaction = history.undo_scope(snapshot.selection)
    local ok, err = pcall(apply_edits)
    local updated = tracker:resolve_selection()

    if snapshot.had_preview then
      state.set_preview_selection(updated, { sync_history = false })
    else
      state_module.move_cursor_to_pos(updated:primary():cursor())
    end

    transaction.commit_now()
    if not ok then
      error(err, 0)
    end
  end

  function formatter.format_selections()
    local snapshot = state.capture_snapshot()
    local buffer = snapshot.buffer
    formatter.cancel(buffer)
    if snapshot.selection:len() ~= 1 then
      vim.notify("format_selections only supports a single selection for now", vim.log.levels.WARN)
      return
    end

    local clients = vim.lsp.get_clients({ bufnr = buffer, method = format_method })
    if #clients == 0 then
      vim.notify("No configured language server supports range formatting", vim.log.levels.WARN)
      return
    end

    local start_row, start_col, end_row, end_col = snapshot.selection:primary():byte_range()
    if #clients > 1 or opts.is_replaying_macro() or vim.fn.reg_executing() ~= "" then
      -- Chain multiple formatters in one undo block and keep formatting in order
      -- with later commands when a macro is replaying.
      apply_format(snapshot, function()
        vim.lsp.buf.format({
          bufnr = buffer,
          timeout_ms = 1000,
          range = { start = { start_row + 1, start_col }, ["end"] = { end_row + 1, end_col } },
        })
      end)
      return
    end

    local client = clients[1]
    local params = vim.lsp.util.make_formatting_params()
    params.range = vim.range(buffer, start_row, start_col, end_row, end_col):to_lsp(client.offset_encoding)
    local win = vim.api.nvim_get_current_win()
    local mode = vim.api.nvim_get_mode().mode
    local tick = vim.api.nvim_buf_get_changedtick(buffer)
    local task = vim.async.run(function()
      return vim.async.timeout(1000, vim.async.run(await_format, client, buffer, params))
    end)
    tasks[buffer] = task
    task:on_complete(vim.schedule_wrap(function(task_error, lsp_error, edits)
      if tasks[buffer] ~= task then
        return
      end
      tasks[buffer] = nil
      if vim.api.nvim_get_current_buf() ~= buffer or vim.api.nvim_get_current_win() ~= win
        or vim.api.nvim_buf_get_changedtick(buffer) ~= tick or vim.api.nvim_get_mode().mode ~= mode
      then
        return
      end
      if not state.matches_snapshot(snapshot, true) then
        return
      end
      if task_error or lsp_error then
        vim.notify(("[LSP][%s] %s"):format(client.name, tostring(task_error or lsp_error.message)), vim.log.levels.WARN)
      elseif edits and #edits > 0 then
        apply_format(snapshot, function()
          vim.lsp.util.apply_text_edits(edits, buffer, client.offset_encoding)
        end)
      end
    end))
  end

  return formatter
end

return M
