require("axelcool1234.remaps")
local current_buffer = vim.api.nvim_get_current_buf
local set_buffer = vim.api.nvim_set_current_buf

local keys = ("gm"):rep(100)
local samples = {}
for trial = 1, 7 do
  vim.cmd.tabnew()
  local first = current_buffer()
  vim.api.nvim_buf_set_lines(first, 0, -1, false, { "first 界" })
  local second = vim.api.nvim_create_buf(true, false)
  set_buffer(second)
  vim.api.nvim_buf_set_lines(second, 0, -1, false, { "second é" })

  vim.api.nvim_feedkeys("gm", "xt!", false)
  assert(current_buffer() == first, "gm should visit the other edited buffer")
  collectgarbage("collect")
  local start = vim.uv.hrtime()
  vim.api.nvim_feedkeys(keys, "xt!", false)
  samples[trial] = (vim.uv.hrtime() - start) / 1e6
  assert(current_buffer() == first, "an even number of jumps should return to the first buffer")
  vim.api.nvim_feedkeys("gm", "xt!", false)
  assert(current_buffer() == second, "both edited buffers should remain reachable")
  vim.cmd.tabclose({ bang = true })
  vim.api.nvim_buf_delete(first, { force = true })
  vim.api.nvim_buf_delete(second, { force = true })
end

table.sort(samples)
print(("100 mapped alternate modified-file jumps: %.3f ms"):format(samples[4]))
