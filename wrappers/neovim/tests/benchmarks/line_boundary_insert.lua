require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")

local function measure(label, lines, keys, pattern, count, final_count)
  local input = vim.api.nvim_replace_termcodes(keys, true, false, true)
  local samples = {}
  for trial = 1, 7 do
    vim.cmd.enew({ bang = true })
    vim.bo.endofline = false
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    helix.select_regex_matches(pattern)
    assert(helix.current_selection():len() == count)
    local start = vim.uv.hrtime()
    vim.api.nvim_feedkeys(input, "xt!", false)
    samples[trial] = (vim.uv.hrtime() - start) / 1e6
    assert(vim.fn.mode() == "n")
    assert(helix.current_selection():len() == final_count)
    assert(vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, true), lines))
  end
  table.sort(samples)
  print(("%s: %.3f ms"):format(label, samples[4]))
end

measure("I and Escape with 600 selections on one row", { "    " .. ("TAG é "):rep(600) }, "I<Esc>", "TAG", 600, 1)

local lines = {}
for row = 1, 160 do
  lines[row] = "    TAG éclair"
end
measure("A and Escape at 160 distinct rows", lines, "A<Esc>", "TAG", 160, 160)
measure("i and Escape with 160 distinct ranges on one row", { ("TAG é "):rep(160) }, "i<Esc>", "TAG", 160, 160)
