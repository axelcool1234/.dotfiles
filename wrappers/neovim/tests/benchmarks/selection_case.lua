require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")

local function measure(label, lines, expected, keys, pattern, selection_count)
  local input = vim.api.nvim_replace_termcodes(keys, true, true, true)
  local samples = {}
  for trial = 1, 7 do
    vim.cmd.enew({ bang = true })
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    helix.select_whole_buffer()
    if pattern then
      helix.select_regex_matches(pattern)
    end
    assert(helix.current_selection():len() == selection_count)
    local start = vim.uv.hrtime()
    vim.api.nvim_feedkeys(input, "xt!", false)
    samples[trial] = (vim.uv.hrtime() - start) / 1e6
    assert(vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), expected))
    assert(helix.current_selection():len() == selection_count)
  end
  table.sort(samples)
  print(("%s %.3f ms"):format(label, samples[4]))
end

local sample = "aBc éΣß é👩‍💻 "
local toggled = "AbC ÉσSS É👩‍💻 "
measure("toggle 7,700 mixed-width graphemes", { sample:rep(700) }, { toggled:rep(700) }, "~", nil, 1)

local lines, upper = {}, {}
for row = 1, 30 do
  lines[row] = ("TAG "):rep(19) .. "tag"
  upper[row] = ("TAG "):rep(19) .. "TAG"
end
measure("uppercase 600 selections with 30 changes", lines, upper, "<M-`>", "TAG|tag", 600)
