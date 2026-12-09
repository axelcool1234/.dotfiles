require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")

vim.api.nvim_buf_set_lines(0, 0, -1, false, { "payload Ω", "tail" })
helix.extend_line()
helix.yank_selection("a")

local function measure(label, row_count, selections_per_row, keys, select_mode)
  local lines = { "payload Ω" }
  for row = 1, row_count do
    lines[row + 1] = ("TAG "):rep(selections_per_row)
  end
  lines[#lines + 1] = "tail"

  local selection_count = row_count * selections_per_row
  local input = vim.api.nvim_replace_termcodes(keys, true, true, true)
  local samples = {}
  for trial = 1, 7 do
    vim.cmd.enew({ bang = true })
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    helix.select_whole_buffer()
    helix.select_regex_matches("TAG")
    assert(helix.current_selection():len() == selection_count)
    if select_mode then
      helix.toggle_select_mode()
    end
    local start = vim.uv.hrtime()
    vim.api.nvim_feedkeys(input, "xt!", false)
    samples[trial] = (vim.uv.hrtime() - start) / 1e6
    assert(vim.api.nvim_buf_line_count(0) == #lines + 2 * selection_count)
    local inserted = keys == '"a2p' and "payload Ω" or ""
    assert(vim.api.nvim_buf_get_lines(0, 2, 3, false)[1] == inserted)
  end
  table.sort(samples)
  print(("%s %.3f ms"):format(label, samples[4]))
end

measure("paste on 300 distinct rows", 300, 1, '"a2p')
measure("paste at 600 selections on 30 rows", 30, 20, '"a2p')
measure("paste at 600 selections on 30 rows in Select mode", 30, 20, '"a2p', true)
measure("add newlines at 600 selections on 30 rows", 30, 20, "2]<Space>")
measure("add newlines at 600 selections on one row", 1, 600, "2]<Space>")
