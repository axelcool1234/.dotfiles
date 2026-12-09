local position = require("axelcool1234.helix.position")
local range = require("axelcool1234.helix.range")
local word = require("axelcool1234.helix.word")
local lpeg = vim.lpeg

local M = {}

-- Helix uses Unicode whitespace to stop a word. The around object uses its
-- own horizontal padding set, which also includes a few format characters.
local category_overrides = {
  ["\v"] = "space",
  ["\f"] = "space",
  ["\r"] = "space",
  ["\u{0085}"] = "space",
  ["\u{2028}"] = "space",
  ["\u{2029}"] = "space",
  ["\u{180E}"] = "symbol",
  ["\u{200B}"] = "symbol",
  ["\u{FEFF}"] = "symbol",
}
local padding = lpeg.S(" \t")
for _, char in ipairs({ "\u{00A0}", "\u{180E}", "\u{202F}", "\u{205F}", "\u{3000}", "\u{FEFF}" }) do
  padding = padding + lpeg.P(char)
end
for codepoint = 0x2000, 0x200B do
  padding = padding + lpeg.P(vim.fn.nr2char(codepoint))
end

local function category(cell)
  local override = category_overrides[cell]
  if override then
    return override
  end
  local byte = cell:byte()
  if (byte < 32 and byte ~= 9) or byte == 127 then
    return "symbol"
  end
  return word.category(cell)
end

local function add_padding(run, read)
  local first, last = run.first, run.last
  local cell = read(last + 1)
  while cell do
    local after = padding:match(cell)
    if not after then break end
    last = last + 1
    -- A partially matched grapheme is included whole at the range boundary.
    if after <= #cell then break end
    cell = read(last + 1)
  end
  if last == run.last then
    cell = read(first - 1)
    while cell and padding:match(cell) == #cell + 1 do
      first = first - 1
      cell = read(first - 1)
    end
  end
  run.outer_first, run.outer_last = first, last
end

function M.new(buffer, long)
  local rows, kinds = {}, {}

  local function kind_at(read, col)
    local cell = read(col)
    if not cell then
      return
    end
    local kind = kinds[cell]
    if not kind then
      kind = category(cell)
      if long and kind ~= "space" then
        kind = "word"
      end
      kinds[cell] = kind
    end
    return kind
  end

  return function(source, around)
    local cursor = source:cursor()
    local row, col = cursor[1], cursor[2]
    local line = rows[row]
    if not line then
      local size, read = position.line_graphemes(buffer, row)
      line = { size = size, read = read }
      rows[row] = line
    end

    -- The empty boundary of an unterminated line can look back into its word.
    if col == line.size + 1 and source:is_empty() and not position.is_newline_pos(buffer, cursor) then
      col = col - 1
    end
    local read = line.read
    local run = line.run
    if not run or col < run.first or col > run.last then
      local kind = kind_at(read, col)
      if not kind or kind == "space" then
        return source
      end
      local first, last = col, col
      while kind_at(read, first - 1) == kind do first = first - 1 end
      while kind_at(read, last + 1) == kind do last = last + 1 end
      run = { first = first, last = last }
      line.run = run
    end

    if around and not run.outer_first then
      add_padding(run, read)
    end
    local first = around and run.outer_first or run.first
    local last = around and run.outer_last or run.last
    return range.from_boundaries(buffer, position.boundary(row, first - 1), position.boundary(row, last))
  end
end

return M
