require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")
local integer = require("axelcool1234.helix.integer")

local function median(label, setup, run, check)
  local samples = {}
  for trial = 1, 11 do
    setup()
    collectgarbage("collect")
    local start = vim.uv.hrtime()
    local result = run()
    samples[trial] = (vim.uv.hrtime() - start) / 1e6
    check(result)
  end
  table.sort(samples)
  print(("%s: %.3f ms"):format(label, samples[6]))
end

local inputs = { "1000", "-0009", "999999999999999", "00000", "445566" }
local expected = { "1017", "0008", "1000000000000016", "00017", "445583" }
median("10,000 decimal increments", function() end, function()
  local results = {}
  for index = 1, 10000 do
    results[index] = integer.increment(inputs[(index - 1) % #inputs + 1], 17)
  end
  return results
end, function(results)
  assert(#results == 10000)
  for index, result in ipairs(results) do
    assert(result == expected[(index - 1) % #expected + 1])
  end
end)

local rows, updated = {}, {}
for index = 1, 100 do
  rows[index] = ("424242 "):rep(4) .. "424242"
  updated[index] = ("424259 "):rep(4) .. "424259"
end
median("mapped increment at 500 selections", function()
  vim.cmd.enew({ bang = true })
  vim.api.nvim_buf_set_lines(0, 0, -1, false, rows)
  helix.select_whole_buffer()
  helix.select_regex_matches("[0-9]+")
  assert(helix.current_selection():len() == 500)
end, function()
  vim.api.nvim_feedkeys(vim.keycode("17<C-a>"), "xt!", false)
end, function()
  assert(vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), updated))
  assert(helix.current_selection():len() == 500)
end)
