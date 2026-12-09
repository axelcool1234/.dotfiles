require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")

local function measure(label, lines, keys, pattern, setup)
  local original_input = vim.fn.input
  local samples = {}
  local input = vim.api.nvim_replace_termcodes(keys, true, false, true)
  for trial = 1, 7 do
    vim.cmd.enew({ bang = true })
    vim.bo.endofline = false
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    helix.select_whole_buffer()
    if setup then
      setup()
    end
    local expected = helix.current_selection():texts()
    vim.fn.input = function() return pattern end
    local start = vim.uv.hrtime()
    vim.api.nvim_feedkeys(input, "xt!", false)
    samples[trial] = (vim.uv.hrtime() - start) / 1e6
    vim.fn.input = original_input
    assert(vim.deep_equal(helix.current_selection():texts(), expected))
  end
  table.sort(samples)
  print(("%s: %.3f ms"):format(label, samples[4]))
end

local long_line = ("éclair "):rep(3000)
measure("keep one selection containing 3,000 matches", { long_line }, "K", "é")
measure("remove using an absent match in one long line", { long_line }, "<M-K>", "Z[0-9]+")

local rows = {}
for row = 1, 300 do
  rows[row] = "TAG " .. ("éclair "):rep(12)
end
measure("keep 300 separate selections containing 12 matches each", rows, "K", "é", function()
  helix.select_regex_matches("^TAG[^\\n]*")
  assert(helix.current_selection():len() == 300)
end)
