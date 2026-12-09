require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")

local function measure(label, lines, keys, setup, check)
  local samples = {}
  for trial = 1, 7 do
    vim.cmd.enew({ bang = true })
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    vim.bo.shiftwidth = 2
    vim.bo.expandtab = true
    setup()
    local start = vim.uv.hrtime()
    vim.api.nvim_feedkeys(keys, "xt!", false)
    samples[trial] = (vim.uv.hrtime() - start) / 1e6
    check()
  end
  table.sort(samples)
  print(("%s: %.3f ms"):format(label, samples[4]))
end

local rows = {}
for row = 1, 320 do
  rows[row] = row % 2 == 1 and "TAG éclair" or "keep"
end
measure("shift 160 disjoint lines by 20 levels", rows, "20>", function()
  helix.select_regex_matches("TAG")
  assert(helix.current_selection():len() == 160)
end, function()
  local first = vim.api.nvim_buf_get_lines(0, 0, 2, true)
  assert(first[1] == (" "):rep(40) .. rows[1] and first[2] == rows[2])
  assert(helix.current_selection():len() == 160)
end)

local line = ("é "):rep(800)
measure("extend 800 ranges to bounds of one line", { line }, "X", function()
  vim.bo.endofline = true
  helix.select_regex_matches("é")
  assert(helix.current_selection():len() == 800)
end, function()
  assert(vim.deep_equal(helix.current_selection():texts(), { line .. "\n" }))
end)
