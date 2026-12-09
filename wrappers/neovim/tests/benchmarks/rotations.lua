require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")

local original = ("A B "):rep(250):sub(1, -2)
local rotated = ("B A "):rep(250):sub(1, -2)

local function measure(label, keys, expected_text, primary)
  local samples = {}
  keys = vim.keycode(keys)
  for trial = 1, 7 do
    vim.cmd.enew({ bang = true })
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { original })
    helix.select_whole_buffer()
    helix.select_regex_matches("[AB]")
    assert(helix.current_selection():len() == 500 and helix.current_selection().primary_index == 1)

    local start = vim.uv.hrtime()
    vim.api.nvim_feedkeys(keys, "xt!", false)
    samples[trial] = (vim.uv.hrtime() - start) / 1e6
    local selection = helix.current_selection()
    assert(selection:len() == 500 and selection.primary_index == primary)
    assert(vim.api.nvim_get_current_line() == expected_text)
  end
  table.sort(samples)
  print(("%s %.3f ms"):format(label, samples[4]))
end

measure("Advance the primary among 500 selections", ")", original, 2)
measure("Wrap to the current primary among 500 selections", "500)", original, 1)
measure("Rotate the contents of 500 selections", "<M-)>", rotated, 2)
