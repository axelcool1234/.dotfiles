require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")
local text = ("é"):rep(1800)
local keys = vim.api.nvim_replace_termcodes("<M-_>", true, false, true)
local samples = {}
for trial = 1, 7 do
  vim.cmd.enew({ bang = true })
  vim.bo.endofline = false
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { text })
  helix.select_regex_matches("é")
  assert(helix.current_selection():len() == 1800)
  local start = vim.uv.hrtime()
  vim.api.nvim_feedkeys(keys, "xt!", false)
  samples[trial] = (vim.uv.hrtime() - start) / 1e6
  assert(vim.deep_equal(helix.current_selection():texts(), { text }))
end
table.sort(samples)
print(("merge 1,800 adjacent graphemes: %.3f ms"):format(samples[4]))
