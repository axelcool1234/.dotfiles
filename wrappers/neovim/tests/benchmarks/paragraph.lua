require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")

local function measure(label, lines, keys, setup, check)
  local samples = {}
  for trial = 1, 7 do
    vim.cmd.enew({ bang = true })
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    setup()
    local start = vim.uv.hrtime()
    vim.api.nvim_feedkeys(keys, "xt!", false)
    samples[trial] = (vim.uv.hrtime() - start) / 1e6
    check(helix.current_selection().ranges[1])
  end
  table.sort(samples)
  print(("%s: %.3f ms"):format(label, samples[4]))
end

local long = {}
for row = 1, 2400 do
  long[row] = row <= 300 and ("TAG%d éclair"):format(row) or "continued"
end
long[#long + 1] = ""
long[#long + 1] = "following paragraph"
long[#long + 1] = "continued"

local function select_tags()
  helix.select_whole_buffer()
  helix.select_regex_matches("TAG[0-9]+")
  assert(helix.current_selection():len() == 300)
end

measure("next paragraph from 300 heads in 2,400 rows", long, "]p", select_tags, function(entry)
  assert(entry:end_cell()[1] == 2401)
end)
measure("inner paragraph from 300 heads in 2,400 rows", long, "mip", select_tags, function(entry)
  assert(entry:start_cell()[1] == 1 and entry:end_cell()[1] == 2400)
end)

local short = { "first", "second", "", "another" }
for row = 5, 10000 do
  short[row] = "continued"
end
measure("next paragraph from one head near the top of 10,000 rows", short, "]p", function()
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
end, function(entry)
  assert(entry:end_cell()[1] == 3)
end)

local repeated = {}
for _ = 1, 12 do
  vim.list_extend(repeated, vim.fn["repeat"]({ "paragraph text" }, 320))
  repeated[#repeated + 1] = ""
end
local repeat_keys = vim.keycode(arg[1] == "separate" and ("<M-.>"):rep(10) or "10<M-.>")
measure("10 paragraph repeat steps across 3,200 rows", repeated, repeat_keys, function()
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.api.nvim_feedkeys("]p", "xt!", false)
end, function(entry)
  assert(entry:start_cell()[1] == 3211 and entry:end_cell()[1] == 3531)
end)
