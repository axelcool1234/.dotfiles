require("axelcool1234.remaps")

local function feed(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "xt!", false)
end

local function measure(label, recording, count, check)
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { ("abcdefghijklmnopqrstuvwxyz"):rep(100) })
  feed('"aQ' .. recording .. "Q")
  local samples = {}
  for trial = 1, 9 do
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    local start = vim.uv.hrtime()
    feed(('"a%dq'):format(count))
    local elapsed = (vim.uv.hrtime() - start) / 1e6
    check(count)
    if trial > 2 then
      samples[#samples + 1] = elapsed
    end
  end
  table.sort(samples)
  print(("%s: %.3f ms"):format(label, samples[4]))
end

local calls = 0
vim.keymap.set("n", "<F5>", function()
  calls = calls + 1
end)
measure("1,000 repetitions of a callback mapping", "<F5>", 1000, function(count)
  assert(calls == count + 1)
  calls = 1
end)
measure("300 repetitions of Helix l", "l", 300, function(count)
  assert(vim.deep_equal(vim.api.nvim_win_get_cursor(0), { 1, count }))
end)
