local M = {}

local function same(left, right)
  return left[1] == right[1] and left[2] == right[2]
end

local function before(left, right)
  return left[1] < right[1] or (left[1] == right[1] and left[2] < right[2])
end

local function splice_end(row, col, rows, end_col)
  return { row + rows, rows == 0 and col + end_col or end_col }
end

local function move_point(point, right, first, last, finish)
  if before(point, first) or (not right and same(point, first)) then
    return point
  end
  if before(last, point) or (right and same(point, last)) then
    local row = finish[1] + point[1] - last[1]
    local col = point[1] == last[1] and finish[2] + point[2] - last[2] or point[2]
    return { row, col }
  end
  return right and finish or first
end

function M.new(namespace)
  local buffers = {}

  local function native_from(buffer, id, pending)
    local row, col, details = unpack(vim.api.nvim_buf_get_extmark_by_id(buffer, namespace, id, { details = true }))
    if not row or details.end_row ~= pending.native_to[1] or details.end_col ~= pending.native_to[2] then
      return nil
    end
    local point = { row, col }
    -- Re-anchoring a native range can record its start separately in the
    -- undo block. Redo may have already restored that endpoint.
    if same(point, pending.native_from) or same(point, pending.from) then
      return point
    end
  end

  local function flush(buffer, pending)
    for id, span in pairs(pending) do
      -- Native undo can restore a mark after the inverse splice. Keep that
      -- position when it differs from the splice's predicted native result.
      if native_from(buffer, id, span) then
        vim.api.nvim_buf_set_extmark(buffer, namespace, span.from[1], span.from[2], {
          id = id,
          end_row = span.to[1],
          end_col = span.to[2],
          right_gravity = true,
          end_right_gravity = false,
          strict = false,
        })
      end
      pending[id] = nil
    end
  end

  local tracker = {}

  function tracker.flush(buffer)
    local watch = buffers[buffer]
    if watch then
      flush(buffer, watch.pending)
    end
  end

  function tracker.watch(buffer)
    local watch = buffers[buffer]
    if not watch then
      watch = { users = 0, pending = {} }
      local pending = watch.pending
      buffers[buffer] = watch

      local function detach()
        if buffers[buffer] == watch then
          buffers[buffer] = nil
        end
      end

      local attached = vim.api.nvim_buf_attach(buffer, false, {
        on_bytes = function(_, _, _, row, col, _, old_rows, old_col, old_bytes, new_rows, new_col, new_bytes)
          if watch.users == 0 then
            detach()
            return true
          end
          local replacing = old_bytes > 0 and new_bytes > 0
          if not replacing and not next(pending) then
            return
          end
          local first = { row, col }
          local last = splice_end(row, col, old_rows, old_col)
          local finish = splice_end(row, col, new_rows, new_col)

          -- Some native commands emit several byte splices before on_lines.
          for id, span in pairs(pending) do
            local raw_from = native_from(buffer, id, span)
            if raw_from then
              span.native_from = move_point(raw_from, true, first, last, finish)
              span.native_to = move_point(span.native_to, false, first, last, finish)
              if replacing and same(span.from, first) and same(span.to, last) then
                span.from, span.to = first, finish
              else
                span.from = move_point(span.from, true, first, last, finish)
                span.to = move_point(span.to, false, first, last, finish)
              end
            else
              pending[id] = nil
            end
          end

          if replacing then
            -- Neovim 0.13 reports the splice before updating the mark tree.
            -- A point query visits only ranges that start at the edit boundary.
            for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buffer, namespace, first, first, { details = true })) do
              local id, details = mark[1], mark[4]
              if not pending[id] and details.end_row == last[1] and details.end_col == last[2] then
                pending[id] = { from = first, to = finish, native_from = finish, native_to = first }
              end
            end
          end
        end,
        on_lines = function()
          if watch.users == 0 then
            detach()
            return true
          end
          flush(buffer, pending)
        end,
        on_reload = function()
          for id in pairs(pending) do
            pending[id] = nil
          end
        end,
        on_detach = detach,
      })
      if not attached then
        detach()
      end
    end
    watch.users = watch.users + 1
    return function()
      watch.users = watch.users - 1
    end
  end

  return tracker
end

return M
