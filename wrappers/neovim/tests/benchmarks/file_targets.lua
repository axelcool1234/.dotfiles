require("axelcool1234.remaps")

local opened
vim.ui.open = function(path)
  opened = path
end

local function measure(label, prefix, target, target_col)
  local samples = {}
  for trial = 1, 7 do
    vim.cmd.enew({ bang = true })
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { prefix .. '"' .. target .. '"' })
    vim.api.nvim_win_set_cursor(0, { 1, #prefix + 1 + target_col })
    opened = nil
    local start = vim.uv.hrtime()
    vim.api.nvim_feedkeys("gf", "xt!", false)
    samples[trial] = (vim.uv.hrtime() - start) / 1e6
    assert(opened == target, vim.inspect(opened))
  end
  table.sort(samples)
  print(("%s %.3f ms"):format(label, samples[4]))
end

local long_url = "https://example.com/" .. ("abc/"):rep(80) .. "target"
measure("URL near the end of a 6,000-byte line", (" x "):rep(2000), "https://example.com/path", 3)
measure("cursor near the start of a long URL", "see ", long_url, 3)
measure("cursor in the middle of a long URL", "see ", long_url, math.floor(#long_url / 2))
