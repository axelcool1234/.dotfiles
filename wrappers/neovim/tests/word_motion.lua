local helix = require("axelcool1234.helix")
local state = require("axelcool1234.helix.state")

local function assert_equal(actual, expected, label)
  if not vim.deep_equal(actual, expected) then
    error(label .. "\nexpected: " .. vim.inspect(expected) .. "\nactual:   " .. vim.inspect(actual))
  end
end

local function reset(lines, row, col0)
  vim.cmd("enew!")
  vim.bo.filetype = "text"
  vim.bo.endofline = false
  local undolevels = vim.bo.undolevels
  vim.bo.undolevels = -1
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  vim.bo.undolevels = undolevels
  vim.api.nvim_win_set_cursor(0, { row or 1, col0 or 0 })
end

local function selection_texts()
  local texts = {}
  for _, entry in ipairs(helix.current_selection().ranges) do
    texts[#texts + 1] = entry:text()
  end
  return texts
end

local function selection_shape()
  local shape = {}
  for index, entry in ipairs(helix.current_selection().ranges) do
    shape[index] = { entry:anchor_cell(), entry:cursor(), entry:is_empty() }
  end
  return shape
end

local basic_cases = {
  { name = "w word", target = "next_word_start", text = "alpha beta", col0 = 0, expected = "alpha " },
  { name = "e word", target = "next_word_end", text = "alpha beta", col0 = 0, expected = "alpha" },
  { name = "b word", target = "prev_word_start", text = "alpha beta", col0 = 6, expected = "alpha " },
  {
    name = "W long word",
    target = "next_long_word_start",
    text = "alpha.!,and next",
    col0 = 0,
    expected = "alpha.!,and ",
  },
  {
    name = "E long word",
    target = "next_long_word_end",
    text = "alpha.!,and next",
    col0 = 0,
    expected = "alpha.!,and",
  },
  {
    name = "B long word",
    target = "prev_long_word_start",
    text = "alpha.!,and next",
    col0 = 12,
    expected = "alpha.!,and ",
  },
  { name = "w punctuation boundary", target = "next_word_start", text = "alpha.!,and", col0 = 0, expected = "alpha" },
  { name = "e punctuation boundary", target = "next_word_end", text = "alpha.!,and", col0 = 5, expected = ".!," },
  { name = "w underscore word", target = "next_word_start", text = "one_two next", col0 = 0, expected = "one_two " },
  {
    name = "W keeps punctuation",
    target = "next_long_word_start",
    text = "...   next",
    col0 = 0,
    expected = "...   ",
  },
  {
    name = "E stops before whitespace",
    target = "next_long_word_end",
    text = "...   next",
    col0 = 0,
    expected = "...",
  },
  { name = "b punctuation", target = "prev_word_start", text = "alpha.!,and", col0 = 8, expected = ".!," },
}

for _, case in ipairs(basic_cases) do
  reset({ case.text }, 1, case.col0)
  helix.apply_word_motion(case.target)
  assert_equal(selection_texts(), { case.expected }, case.name)
end

do
  reset({ "one two three four" })
  helix.apply_word_motion("next_word_start", 3)
  assert_equal(selection_texts(), { "three " }, "counted w should select the final traversed segment")

  reset({ "one two" })
  helix.apply_word_motion("next_word_start", 999)
  assert_equal(selection_texts(), { "two" }, "excessive w counts should retain the final partial motion")

  reset({ "one two" }, 1, 6)
  helix.apply_word_motion("prev_word_start", 999)
  assert_equal(selection_texts(), { "one " }, "excessive b counts should retain the final partial motion")
end

do
  local text = "one.!,two three four"
  local counted_cases = {
    { target = "next_word_start", col0 = 0 },
    { target = "next_word_end", col0 = 0 },
    { target = "prev_word_start", col0 = #text - 1 },
    { target = "next_long_word_start", col0 = 0 },
    { target = "next_long_word_end", col0 = 0 },
    { target = "prev_long_word_start", col0 = #text - 1 },
  }
  for _, case in ipairs(counted_cases) do
    reset({ text }, 1, case.col0)
    helix.apply_word_motion(case.target, 2)
    local counted = selection_shape()

    reset({ text }, 1, case.col0)
    helix.apply_word_motion(case.target)
    helix.apply_word_motion(case.target)
    assert_equal(selection_shape(), counted, case.target .. " count should match two successive motions")
  end
end

do
  for _, target in ipairs({
    "next_word_start",
    "next_word_end",
    "prev_word_start",
    "next_long_word_start",
    "next_long_word_end",
    "prev_long_word_start",
  }) do
    reset({ "" })
    local before = selection_shape()
    helix.apply_word_motion(target)
    assert_equal(selection_shape(), before, target .. " should be a no-op in an empty buffer")
  end

  reset({ "last" }, 1, 3)
  local before = selection_shape()
  helix.apply_word_motion("next_word_start")
  assert_equal(selection_shape(), before, "a failed forward motion should preserve the selection")

  reset({ "first" }, 1, 0)
  before = selection_shape()
  helix.apply_word_motion("prev_word_start")
  assert_equal(selection_shape(), before, "a failed backward motion should preserve the selection")
end

do
  reset({ "one", "", "", "   two" })
  helix.apply_word_motion("next_word_start", 2)
  assert_equal(helix.primary_range():cursor(), { 4, 3 }, "w should bridge newline groups and leading whitespace")

  reset({ "", "", "" })
  helix.apply_word_motion("next_word_start")
  assert_equal(helix.primary_range():cursor(), { 3, 1 }, "w should traverse an all-newline buffer")

  reset({ "ヒーリクス 次" })
  helix.apply_word_motion("next_word_start")
  assert_equal(selection_texts(), { "ヒーリクス " }, "w should group multibyte letters as a word")

  reset({ "éclair.次" })
  helix.apply_word_motion("next_word_start")
  assert_equal(selection_texts(), { "éclair" }, "w should distinguish a Unicode word from punctuation")
end

do
  reset({ "⊢ x✝ :: l✝ ++ [x✝] = (x✝ :: l✝ ++ [x✝]).reverse", "next line" })
  local segments = {
    "⊢ ", "x", "✝ ", ":: ", "l", "✝ ", "++ ", "[", "x", "✝", "] ", "= ",
    "(", "x", "✝ ", ":: ", "l", "✝ ", "++ ", "[", "x", "✝", "]).", "reverse",
  }
  local column = 0
  for index, segment in ipairs(segments) do
    helix.apply_word_motion("next_word_start")
    column = column + vim.fn.strchars(segment, true)
    local label = ("w press %d on a Lean goal"):format(index)
    assert_equal(selection_texts(), { segment }, label .. " should select the next segment")
    assert_equal(helix.primary_range():cursor(), { 1, column }, label .. " should stay on the goal line")
  end
  helix.apply_word_motion("next_word_start")
  assert_equal(selection_texts(), { "next " }, "w should move to the next line after the goal")

  reset({ "aé✝z" })
  helix.apply_word_motion("next_word_start", 2)
  assert_equal(selection_texts(), { "✝" }, "counted w should advance over a combining sequence and a symbol")
  assert_equal(helix.primary_range():cursor(), { 1, 3 }, "w should count the combining sequence as one cell")
end

do
  reset({ "one two", "three four" })
  helix.select_whole_buffer()
  helix.select_regex_matches("^o|^t")
  helix.apply_word_motion("next_word_start")
  assert_equal(selection_texts(), { "one ", "three " }, "w should move every cursor independently")

  reset({ "one two three" })
  helix.toggle_select_mode()
  local anchor = vim.deepcopy(helix.primary_range():anchor_cell())
  helix.apply_word_motion("next_word_start", 2)
  assert_equal(helix.primary_range():anchor_cell(), anchor, "select-mode w should retain its original anchor")
  assert_equal(selection_texts(), { "one two " }, "select-mode counted w should extend through every segment")
end

do
  local long = ("é中"):rep(145)
  reset({ long .. " tail" })
  helix.apply_word_motion("next_word_end")
  assert_equal(selection_texts(), { long }, "e should scan a word containing composed graphemes")
  assert_equal(helix.primary_range():cursor(), { 1, 290 }, "e should end on the final grapheme")

  reset({ long .. " tail" }, 1, #long)
  helix.apply_word_motion("prev_word_start")
  assert_equal(selection_texts(), { long .. " " }, "b should scan a composed word in reverse")
  assert_equal(helix.primary_range():cursor(), { 1, 1 }, "b should end on the first grapheme")
end

print("word-motion-tests-ok")
