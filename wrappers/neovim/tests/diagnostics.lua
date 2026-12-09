local diagnostics = require("axelcool1234.helix.diagnostics")

local buffer = vim.api.nvim_create_buf(false, true)
local namespace = vim.api.nvim_create_namespace("test-diagnostic-navigation")
local graphemes = { "a", "Ω", "界", "é", "👩‍💻", "∀" }
local rows, cells = {}, {}
for row = 1, 6 do
  local byte = 0
  for col, grapheme in ipairs(graphemes) do
    cells[#cells + 1] = { row = row, col = col, byte = byte }
    byte = byte + #grapheme
  end
  cells[#cells + 1] = { row = row, col = #graphemes + 1, byte = byte }
  rows[row] = table.concat(graphemes)
end
vim.bo[buffer].endofline = false
vim.api.nvim_buf_set_lines(buffer, 0, -1, false, rows)

local seed = 90541
local function random(limit)
  seed = (seed * 16807) % 2147483647
  return seed % limit + 1
end

local function choose(stops, start, forward, count)
  local target
  local step = forward and 1 or -1
  for _ = 1, count do
    local found = false
    for candidate = start + step, forward and #cells or 1, step do
      if stops[candidate] then
        target = { candidate, stops[candidate] }
        start = forward and target[2] or target[1]
        found = true
        break
      end
    end
    if not found then
      break
    end
  end
  return target
end

for fixture = 1, 64 do
  local stops, published = {}, {}
  for start = #cells - 1, 1, -1 do
    if random(3) == 1 then
      local finish = math.min(start + random(6) - 2, #cells - 1)
      local head = cells[math.max(start, finish + 1)]
      local first = cells[start]
      stops[start] = math.max(start, finish)
      published[#published + 1] = {
        lnum = first.row - 1,
        col = first.byte,
        end_lnum = head.row - 1,
        end_col = head.byte,
        message = ("fixture %d, stop %d"):format(fixture, start),
      }
    end
  end
  vim.diagnostic.set(namespace, buffer, published, {
    signs = false,
    underline = false,
    virtual_text = false,
  })
  local index = diagnostics.index(buffer)
  for query = 1, 8 do
    local start = random(#cells - 1)
    local forward, count = query % 2 == 0, random(8)
    local cursor = cells[start]
    local expected = choose(stops, start, forward, count)
    local actual = diagnostics.relative(index, { cursor.row, cursor.col }, forward, count)
    local context = ("fixture %d, query %d, from cell %d"):format(fixture, query, start)
    if expected then
      assert(actual, context)
      local first, last = cells[expected[1]], cells[expected[2]]
      local head = forward and last or first
      assert(vim.deep_equal(actual:start_cell(), { first.row, first.col }), context .. " start")
      assert(vim.deep_equal(actual:end_cell(), { last.row, last.col }), context .. " end")
      assert(vim.deep_equal(actual:cursor(), { head.row, head.col }), context .. " cursor")
    else
      assert(actual == nil, context .. " should stop at the buffer edge")
    end
  end
end

vim.api.nvim_buf_delete(buffer, { force = true })
print("diagnostics-tests-ok (512 comparisons)")
