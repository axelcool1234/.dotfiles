require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")

local function measure(label, lines, keys, column, check, setup)
  local samples = {}
  for trial = 1, 7 do
    vim.cmd.enew({ bang = true })
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    vim.bo.tabstop = 4
    vim.api.nvim_win_set_cursor(0, { 1, column })
    if setup then
      setup()
    end
    local start = vim.uv.hrtime()
    vim.api.nvim_feedkeys(keys, "xt!", false)
    samples[trial] = (vim.uv.hrtime() - start) / 1e6
    check(helix.current_selection())
  end
  table.sort(samples)
  print(("%s: %.3f ms"):format(label, samples[4]))
end

local counted = {}
for row = 1, 150 do
  counted[row] = "first 界"
end
measure("add 120 cursors with one count", counted, "120C", 6, function(selection)
  assert(selection:len() == 121 and selection:primary():cursor()[1] == 121)
end)

local long_prefix = ("é\t界é"):rep(430)
local long_rows = vim.fn["repeat"]({ long_prefix .. " Z" }, 121)
local function check_long_clones(selection)
  assert(selection:len() == 121 and selection:primary():cursor()[1] == 121)
  assert(selection:primary():text() == "Z")
end
measure("clone across 120 identical long Unicode rows", long_rows, "120C", #long_prefix + 1, check_long_clones)

for row, text in ipairs(long_rows) do
  long_rows[row] = text .. row
end
measure("clone across 120 distinct long Unicode rows", long_rows, "120C", #long_prefix + 1, check_long_clones)

local repeated = vim.fn["repeat"]({ long_prefix .. " Z" }, 500)
repeated[501] = long_prefix .. " R"
measure("gj across 500 selections on long rows", repeated, "gj", 0, function(selection)
  assert(selection:len() == 500 and selection:primary():cursor()[1] == 2)
  assert(selection.ranges[500]:text() == "R")
end, function()
  helix.select_regex_matches("Z")
  assert(helix.current_selection():len() == 500)
end)

local skipped = { "12345" }
for row = 2, 2400 do
  skipped[row] = "é"
end
skipped[#skipped + 1] = "\tx"
measure("find one matching column past 2,399 short rows", skipped, "C", 4, function(selection)
  assert(selection:len() == 2 and selection:primary():cursor()[1] == 2401)
end)

measure("clone one cursor to the next row", counted, "C", 6, function(selection)
  assert(selection:len() == 2 and selection:primary():cursor()[1] == 2)
end)

local split = { ("é"):rep(6000) }
for row = 2, 899 do
  split[row] = "body"
end
split[900] = split[1]
local split_key = vim.api.nvim_replace_termcodes("<M-s>", true, false, true)
measure("split 900 selected lines with long endpoint rows", split, split_key, 0, function(selection)
  assert(selection:len() == 900 and selection.ranges[1]:end_cell()[2] == 6000)
end, function()
  vim.bo.endofline = true
  helix.select_whole_buffer()
end)
