require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")

local function measure(label, lines, pattern, keys, check, setup)
  local samples = {}
  local input = vim.api.nvim_replace_termcodes(keys, true, true, true)
  for trial = 1, 7 do
    vim.cmd.enew({ bang = true })
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    helix.select_whole_buffer()
    if pattern then
      helix.select_regex_matches(pattern)
    end
    if setup then
      setup()
    end
    local start = vim.uv.hrtime()
    vim.api.nvim_feedkeys(input, "xt!", false)
    samples[trial] = (vim.uv.hrtime() - start) / 1e6
    check()
  end
  table.sort(samples)
  print(("%s %.3f ms"):format(label, samples[4]))
end

for _, fixture in ipairs({ { 100, 5, "balanced" }, { 350, 750, "ragged" } }) do
  local row_count, column_count, label = unpack(fixture)
  local lines = {}
  local selection_count = 0
  for row = 1, row_count do
    local columns = (label == "balanced" or row == row_count) and column_count or 1
    lines[row] = ("a"):rep(row % 11 + 1) .. ("=x "):rep(columns)
    selection_count = selection_count + columns
  end
  measure("align " .. label, lines, "[=]", "&", function()
    local updated = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    assert(helix.current_selection():len() == selection_count)
    assert(updated[1]:find("=", 1, true) == updated[row_count]:find("=", 1, true))
  end)
end

local single_row = ("é界 \t=x "):rep(1000)
measure("align 1,000 selections on one row", { single_row }, "[=]", "&", function()
  assert(vim.api.nvim_get_current_line() == single_row)
  assert(helix.current_selection():len() == 1000)
  assert(vim.g.helix_mode_label == "NORMAL")
end, helix.toggle_select_mode)

measure("join 500 lines", vim.fn["repeat"]({ "  é token " }, 500), nil, "J", function()
  assert(vim.api.nvim_buf_line_count(0) == 1)
  assert(vim.api.nvim_get_current_line():find("é token  é token", 1, true))
end)

local blank_run = vim.fn["repeat"]({ " \t" }, 500)
blank_run[1], blank_run[#blank_run] = "  é token ", "  tail"
measure("join 498 blank lines", blank_run, nil, "J", function()
  assert(vim.api.nvim_buf_line_count(0) == 1)
  assert(vim.api.nvim_get_current_line() == "  é token  tail")
end)

local rotation = {}
local range_count, count = 1100, 540
for row = 1, range_count do
  rotation[row] = "a AX" .. row .. " value"
end
measure("rotate 1,100 ranges by 540", rotation, "AX[0-9]+", count .. "<M-)>", function()
  local selection = helix.current_selection()
  assert(selection:len() == range_count and selection.primary_index == count + 1)
  assert(vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] == rotation[range_count - count + 1])
end)
