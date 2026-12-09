local position = require("axelcool1234.helix.position")
local lpeg = vim.lpeg

local M = {}

-- Rust's char::is_whitespace() uses the Unicode White_Space property.
local forward_space = lpeg.S(" \t\n\v\f\r") ^ 1
local backward_space = forward_space
for _, char in ipairs({
  "\u{0085}", "\u{00A0}", "\u{1680}",
  "\u{2000}", "\u{2001}", "\u{2002}", "\u{2003}", "\u{2004}", "\u{2005}",
  "\u{2006}", "\u{2007}", "\u{2008}", "\u{2009}", "\u{200A}",
  "\u{2028}", "\u{2029}", "\u{202F}", "\u{205F}", "\u{3000}",
}) do
  forward_space = forward_space + lpeg.P(char)
  backward_space = backward_space + lpeg.P(char:reverse())
end
local leading = forward_space ^ 0
local trailing = backward_space ^ 0
local row_batch_size = 64

function M.is_blank(text)
  return leading:match(text) == #text + 1
end

local function edge(buffer, from, to, backward, first_row, first_line)
  -- A range that ends at a line start contains none of that row's text.
  local last_row = to.col == 0 and to.row - 1 or to.row
  local row = backward and last_row or from.row
  local stop = backward and first_row or last_row
  local step = backward and -1 or 1
  local lines, batch_start, batch_end
  for current = row, stop, step do
    local line
    if current == first_row then
      line = first_line
    elseif current == row then
      line = position.line_text(buffer, current)
    else
      -- Fetch more rows only after the edge row has no retained text.
      if not lines or current < batch_start or current > batch_end then
        batch_start = backward and math.max(stop, current - row_batch_size + 1) or current
        batch_end = backward and current or math.min(stop, current + row_batch_size - 1)
        lines = vim.api.nvim_buf_get_lines(buffer, batch_start - 1, batch_end, true)
      end
      line = lines[current - batch_start + 1]
    end
    local start_byte = current == from.row and position.byte_col0_from_grapheme_col(line, from.col + 1) or 0
    local end_byte = current == to.row and position.byte_col0_from_grapheme_col(line, to.col + 1) or #line
    if start_byte < end_byte then
      local byte
      if backward then
        local text = line:sub(start_byte + 1, end_byte):reverse()
        byte = end_byte - trailing:match(text)
      elseif end_byte == #line then
        byte = leading:match(line, start_byte + 1) - 1
      else
        byte = start_byte + leading:match(line:sub(start_byte + 1, end_byte)) - 1
      end
      if byte >= start_byte and byte < end_byte then
        local col = position.grapheme_col_from_byte_col0(line, byte)
        -- Keep a whole grapheme when its first or last scalars are whitespace.
        return position.boundary(current, backward and col or col - 1), line
      end
    end
  end
end

function M.bounds(buffer, from, to)
  local first, first_line = edge(buffer, from, to, false)
  if first then
    local last = edge(buffer, from, to, true, first.row, first_line)
    return first, last
  end
end

return M
