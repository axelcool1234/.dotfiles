local position = require("axelcool1234.helix.position")
local repeat_module = require("axelcool1234.helix.repeat_motion")

local M = {}
local cached_row_count = 128

local function step(buffer, cell, forward)
  local move = forward and position.next_pos or position.prev_pos
  return move(buffer, cell)
end

local function newline_motion(buffer, count, forward, till)
  local last = position.logical_line_count(buffer)
  return function(origin)
    if till then
      origin = step(buffer, origin, forward)
    end
    local row = origin[1]
    if forward then
      row = row + count - (position.is_newline_pos(buffer, origin) and 0 or 1)
    else
      row = row - count
    end
    if row >= 1 and row < last then
      local target = { row, position.cursor_max_column(buffer, row) }
      return till and step(buffer, target, not forward) or target
    end
  end
end

local function literal_motion(buffer, char, count, forward, till)
  local needle = forward and char or char:reverse()
  local scalar = #char == 1 or vim.str_utfindex(char, "utf-32") == 1
  local rows = {}
  local last = position.line_count(buffer)

  local function row_text(row)
    -- Reuse nearby rows across cursors without retaining an entire file on a miss.
    local slot = (row - 1) % cached_row_count + 1
    local entry = rows[slot]
    if not entry or entry.row ~= row then
      local line = position.line_text(buffer, row)
      entry = { row = row, line = line, search = forward and line or line:reverse() }
      rows[slot] = entry
    end
    return entry
  end

  local function target_cell(row, line, byte)
    if till and scalar then
      byte = byte + (forward and -1 or #char)
      if byte < 0 then
        return { row - 1, position.cursor_max_column(buffer, row - 1) }
      end
    end
    local target = { row, position.grapheme_col_from_byte_col0(line, byte) }
    return till and not scalar and step(buffer, target, not forward) or target
  end

  return function(origin)
    if till and not scalar then
      origin = step(buffer, origin, forward)
    end
    local row, col = origin[1], origin[2]
    local first = forward and row or math.min(row, last)
    local offset = 1
    local exclude
    if first == row and row <= last then
      local line = row_text(row).line
      local from = position.byte_col0_from_grapheme_col(line, forward and col + 1 or col)
      offset = (forward and from or #line - from) + 1
      if till and scalar then
        -- Till excludes the adjacent scalar. A newline cursor starts the
        -- forward search on the following physical row.
        if forward and from == #line and position.is_newline_pos(buffer, origin) then
          first, offset = first + 1, 1
        end
        exclude = offset
      end
    end

    local remaining = count
    for current = first, forward and last or 1, forward and 1 or -1 do
      local text = row_text(current)
      local found = text.search:find(needle, offset, true)
      while found do
        if found ~= exclude then
          local byte = forward and found - 1 or #text.line - found - #char + 1
          if scalar or position.grapheme_at(text.line, position.grapheme_col_from_byte_col0(text.line, byte)) == char then
            remaining = remaining - 1
            if remaining == 0 then
              return target_cell(current, text.line, byte)
            end
          end
        end
        found = text.search:find(needle, found + 1, true)
      end
      offset, exclude = 1, nil
    end
  end
end

function M.motion(buffer, kind, char, count)
  local forward = kind == "f" or kind == "t"
  local till = kind == "t" or kind == "T"
  if char == "\r" or char == "\n" then
    return newline_motion(buffer, count, forward, till)
  end
  if char ~= "" then
    return literal_motion(buffer, char, count, forward, till)
  end
end

function M.mapping(apply, repeat_motion, getcharstr)
  return function(kind)
    return function()
      local count = vim.v.count1
      local char = getcharstr()
      if not char then
        return
      end

      repeat_motion.remember(function()
        apply(kind, char, count)
      end, function()
        apply(repeat_module.opposite(kind), char, count)
      end)
      apply(kind, char, count)
    end
  end
end

return M
