require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")

local function measure(label, rows, targets)
  local lines = { "header" }
  for row = 1, rows do
    lines[#lines + 1] = row <= targets and ("    TAG%d éclair"):format(row) or "    repeated text"
  end
  lines[#lines + 1] = "footer"

  local samples = {}
  for trial = 1, 7 do
    vim.cmd.enew({ bang = true })
    vim.bo.tabstop = 4
    vim.bo.shiftwidth = 4
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    if targets > 1 then
      helix.select_whole_buffer()
      helix.select_regex_matches("TAG[0-9]+")
      assert(helix.current_selection():len() == targets)
    else
      vim.api.nvim_win_set_cursor(0, { 2, 4 })
    end
    local start = vim.uv.hrtime()
    vim.api.nvim_feedkeys("mii", "xt!", false)
    samples[trial] = (vim.uv.hrtime() - start) / 1e6
    local selection = helix.current_selection()
    assert(selection:len() == 1)
    local first, last = selection:primary():line_span()
    assert(first == 2 and last == rows + 1)
  end
  table.sort(samples)
  print(("%s %.3f ms"):format(label, samples[4]))
end

measure("One cursor in a four-row block", 4, 1)
measure("One cursor in a 1,200-row block", 1200, 1)
measure("120 cursors in a 1,200-row block", 1200, 120)
