require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")

local function measure(label, lines, pattern, keys, expected_text, expected_start)
  vim.cmd.enew({ bang = true })
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { expected_text })
  helix.select_regex_matches(pattern)

  local samples = {}
  for trial = 1, 9 do
    vim.cmd.enew({ bang = true })
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    local start = vim.uv.hrtime()
    vim.api.nvim_feedkeys(keys, "xt!", false)
    local elapsed = (vim.uv.hrtime() - start) / 1e6
    local match = helix.primary_range()
    assert(match:text() == expected_text and vim.deep_equal(match:start_cell(), expected_start), label)
    if trial > 2 then
      samples[#samples + 1] = elapsed
    end
  end
  table.sort(samples)
  print(("%s: %.3f ms"):format(label, samples[4]))
end

measure("100 repeats on a line with 6,000 matches", { "x " .. ("tag "):rep(6000) }, "tag", "100n", "tag", { 1, 399 })
local rows = {}
for row = 1, 2000 do
  rows[row] = "x ∀"
end
measure("100 repeats on separate lines", rows, "∀", "100n", "∀", { 100, 3 })
measure("1 repeat on a short line", { "x alpha beta gamma alpha" }, "alpha", "n", "alpha", { 1, 3 })
