require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")

local buffer = vim.api.nvim_get_current_buf()
local line = "\t  alpha éclair"
local commented = "\t  -- alpha éclair"
local count = tonumber(arg[1]) or 500
local before = vim.fn["repeat"]({ line }, count)
local after = vim.fn["repeat"]({ commented }, count)
local keys = vim.keycode("<leader>c")

vim.bo[buffer].filetype = "text"
vim.bo[buffer].commentstring = "-- %s"
vim.api.nvim_buf_set_lines(buffer, 0, -1, false, before)
helix.select_whole_buffer()

local samples = {}
for trial = 1, 11 do
  collectgarbage("collect")
  local start = vim.uv.hrtime()
  vim.api.nvim_feedkeys(keys, "xt!", false)
  samples[trial] = (vim.uv.hrtime() - start) / 1e6
  assert(vim.deep_equal(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), after))

  vim.api.nvim_feedkeys(keys, "xt!", false)
  assert(vim.deep_equal(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), before))
end
table.sort(samples)
print(("mapped comment across %d lines: %.3f ms"):format(count, samples[6]))
