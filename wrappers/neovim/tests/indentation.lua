local indentation = require("axelcool1234.helix.indentation")
local position = require("axelcool1234.helix.position")
local range = require("axelcool1234.helix.range")

local fragments = {
  { "", -1 },
  { "word", 0 },
  { "  \tX", 1 },
  { "\t", 1 },
  { "\t    \0α", 2 },
  { "        \u{0301}x", 2 },
  { "\t \t\tx", 3 },
  { "   ", 0 },
  { "\t\t\t\t👩‍💻", 4 },
}

local function expected_rows(levels, first, last, last_row, count, around)
  local minimum = math.huge
  for row = first, last do
    if levels[row] >= 0 then
      minimum = math.min(minimum, levels[row])
    end
  end
  if minimum == math.huge then
    return
  end
  minimum = minimum + 1 - count
  local function includes(row)
    local level = row >= 1 and row <= last_row and levels[row]
    return level and ((around and level < 0) or (minimum >= 0 and level >= minimum))
  end
  while includes(first - 1) do first = first - 1 end
  while includes(last + 1) do last = last + 1 end
  return first, last
end

local buffer = vim.api.nvim_create_buf(false, true)
math.randomseed(90631)
vim.api.nvim_buf_call(buffer, function()
  vim.bo.tabstop = 4
  for trial = 1, 96 do
    local lines, levels = {}, {}
    for row = 1, math.random(6, 64) do
      local fragment = fragments[math.random(#fragments)]
      lines[row], levels[row] = fragment[1], fragment[2]
    end
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
    vim.bo.endofline = trial % 2 == 0
    vim.bo.shiftwidth = trial % 3 == 0 and 0 or 4
    vim.bo.vartabstop = trial % 4 == 0 and "2,7" or ""
    local last_row = position.logical_line_count(buffer)
    levels[#lines + 1] = -1
    local count = math.random(1, 4)
    local around = trial % 3 ~= 0
    local select = indentation.textobject(buffer, count, around)

    for step = 1, 96 do
      local first = math.random(last_row)
      local last = math.min(last_row, first + math.random(0, 8))
      local source = range.full_lines(buffer, first, last, step % 2 == 0)
      local actual = select(source)
      first, last = source:line_span()
      local start_row, end_row = expected_rows(levels, first, last, last_row, count, around)
      if start_row then
        assert(vim.deep_equal(actual:from(), position.boundary(start_row, 0)))
        local end_col = position.grapheme_count(lines[end_row] or "")
        assert(vim.deep_equal(actual:to(), position.boundary(end_row, end_col)))
        assert(actual:direction() == (source:direction() < 0 and -1 or 1))
      else
        assert(actual == source)
      end
    end
  end
end)
vim.api.nvim_buf_delete(buffer, { force = true })
print("indentation-tests-ok (9216 comparisons)")
