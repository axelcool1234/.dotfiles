require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")

local function median(label, rows)
  vim.cmd.enew({ bang = true })
  vim.o.lines = 58
  vim.wo.wrap = false
  vim.api.nvim_buf_set_lines(0, 0, -1, false, rows)
  local samples = {}
  for trial = 1, 7 do
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.cmd.redraw()
    vim.api.nvim_feedkeys(vim.keycode("xa<CR>"), "n", false)
    local start = vim.uv.hrtime()
    helix.flash_jump()
    samples[trial] = (vim.uv.hrtime() - start) / 1e6
    assert(vim.deep_equal(vim.api.nvim_win_get_cursor(0), { 1, 2 }))
  end
  table.sort(samples)
  print(("%s: %.3f ms"):format(label, samples[4]))
end

median("short visible lines", { "@ xa beta", "@ xa gamma", "@ xa delta" })
median("1,750 visible matches", vim.fn["repeat"]({ "@ " .. ("xa é "):rep(35) }, 50))
median("2,500 matches on one line", { "@ " .. ("xa é "):rep(2500) })
