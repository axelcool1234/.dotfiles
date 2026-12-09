local position = require("axelcool1234.helix.position")
local range = require("axelcool1234.helix.range")
local selection = require("axelcool1234.helix.selection")
local motion = require("axelcool1234.helix.motion")
local buffer = vim.api.nvim_get_current_buf()
local source, result
local motions = motion.new({
  state = {
    extend_mode_active = function()
      return false
    end,
    current_selection = function()
      return source
    end,
    set_preview_selection = function(found)
      result = found
    end,
    exit_extend_mode = function() end,
  },
})

local function median(label, trials, run)
  run()
  local times = {}
  for i = 1, trials do
    local before = vim.uv.hrtime()
    run()
    times[i] = (vim.uv.hrtime() - before) / 1e6
  end
  table.sort(times)
  print(("%-35s %8.3f ms"):format(label, times[math.ceil(trials / 2)]))
end

local function find_fixture(label, lines, start, kind, needle, expected)
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
  source = selection.single(buffer, range.cursor_cell(buffer, start))
  median(label, 7, function()
    result = nil
    motions.find_char(kind, needle, 1)
    assert(vim.deep_equal(result and result:primary():cursor(), expected))
  end)
end

local line = ("aéx\t"):rep(25)
local rows = vim.fn["repeat"]({ line }, 300)
rows[300] = line .. "Z"
find_fixture("forward across 300 lines", rows, { 1, 1 }, "f", "Z", { 300, 101 })
rows[1] = "Z" .. line
find_fixture("backward across 300 lines", rows, { 300, 101 }, "F", "Z", { 1, 1 })
find_fixture("miss across 300 lines", rows, { 1, 1 }, "f", "Ω")
find_fixture("near match on a long line", { ("ab"):rep(3000) }, { 1, 1 }, "f", "b", { 1, 2 })
find_fixture("far match on a long line", { ("ab"):rep(3000) .. "Z" }, { 1, 1 }, "f", "Z", { 1, 6001 })

local function word_fixture(label, line, start, target, expected)
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { line })
  source = selection.single(buffer, range.cursor_cell(buffer, start))
  median(label, 7, function()
    result = nil
    motions.apply_word(target, 1)
    assert(vim.deep_equal(result and result:primary():cursor(), expected))
  end)
end

word_fixture("short word on a long line", "one " .. ("é"):rep(6000), { 1, 1 }, "next_word_start", { 1, 4 })
word_fixture("forward across 6,000 ASCII cells", ("a"):rep(6000) .. " x", { 1, 1 }, "next_word_end", { 1, 6000 })
word_fixture("forward across 6,000 composed cells", ("é"):rep(6000) .. " x", { 1, 1 }, "next_word_end", { 1, 6000 })
word_fixture("backward across 6,000 Unicode cells", ("é"):rep(6000) .. " x", { 1, 6002 }, "prev_word_start", { 1, 1 })

local long = ("é\t😀ab"):rep(1200)
local target = position.display_col_from_grapheme_col(long, 5700)
median("display col on a long Unicode line", 7, function()
  assert(position.grapheme_col_from_display_col(long, target) == 5700)
end)
vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { long })
median("buffer display col on a long Unicode line", 7, function()
  assert(position.grapheme_col_at_display_col(buffer, 1, target) == 5700)
end)
median("display col on a short line", 101, function()
  assert(position.grapheme_col_from_display_col("foobar baz", 4) == 4)
end)

local range_count = 3000
vim.api.nvim_buf_set_lines(buffer, 0, -1, false, vim.fn["repeat"]({ "é token" }, range_count))
local ranges = {}
for row = range_count, 1, -1 do
  ranges[#ranges + 1] = range.from_span_cells(buffer, { row, 7 }, { row, 3 })
end
median("normalize 3,000 ranges", 11, function()
  local normalized = selection.new(buffer, ranges, 1)
  assert(normalized:len() == range_count and normalized.primary_index == range_count)
end)

local helix = require("axelcool1234.helix")
require("axelcool1234.remaps")

local function horizontal_fixture(label, lines, start, keys, expected, trials)
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
  median(label, trials, function()
    vim.api.nvim_win_set_cursor(0, start)
    vim.api.nvim_feedkeys(keys, "xt", false)
    assert(vim.deep_equal(vim.api.nvim_win_get_cursor(0), expected))
  end)
end

local composed = { ("é"):rep(6001) }
horizontal_fixture("l on a long Unicode line", composed, { 1, 0 }, "l", { 1, 3 }, 101)
horizontal_fixture("6,000l across composed cells", composed, { 1, 0 }, "6000l", { 1, 18000 }, 7)
horizontal_fixture("6,000h across composed cells", composed, { 1, 18000 }, "6000h", { 1, 0 }, 7)
local short_rows = {}
for row = 1, 2000 do
  short_rows[row] = row % 2 == 1 and "é" or ""
end
short_rows[2001] = "tail"
horizontal_fixture("3,000l across 2,000 rows", short_rows, { 1, 0 }, "3000l", { 2001, 0 }, 7)

vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { ("wide 界 "):rep(100) })
median("1,000 single-cursor line starts", 9, function()
  for _ = 1, 1000 do
    vim.api.nvim_win_set_cursor(0, { 1, 80 })
    helix.goto_line_start()
  end
  assert(vim.deep_equal(vim.api.nvim_win_get_cursor(0), { 1, 0 }))
end)
