require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")

local function measure(label, source, expected, pattern, command, selection_count, result_counts, fileformat)
  local keys = vim.api.nvim_replace_termcodes(command, true, true, true)
  local samples = {}
  local result_count
  for trial = 1, 7 do
    vim.cmd.enew({ bang = true })
    vim.bo.fileformat = fileformat or "unix"
    vim.api.nvim_buf_set_lines(0, 0, -1, false, source)
    helix.select_whole_buffer()
    helix.select_regex_matches(pattern)
    assert(helix.current_selection():len() == selection_count)
    local start = vim.uv.hrtime()
    vim.api.nvim_feedkeys(keys, "xt!", false)
    samples[trial] = (vim.uv.hrtime() - start) / 1e6
    assert(vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), expected))
    result_count = helix.current_selection():len()
    assert(result_counts[result_count])
  end
  table.sort(samples)
  print(("%s %.3f ms (%d result ranges)"):format(label, samples[4], result_count))
end

local function replace_cells(label, rows, per_row, separator)
  local source = vim.fn["repeat"]({ ("aéX" .. separator):rep(per_row) }, rows)
  local expected = vim.fn["repeat"]({ ("界界界" .. separator):rep(per_row) }, rows)
  local count = rows * per_row
  local results = separator == "" and { true, true } or { [count] = true }
  measure(label, source, expected, "aéX", "r界", count, results)
end

replace_cells("replace 600 separated selections on 1 row", 1, 600, "  ")
replace_cells("replace 160 selections on 160 rows", 160, 1, "  ")
replace_cells("replace 600 touching selections on 1 row", 1, 600, "")

local newlines = vim.fn["repeat"]({ "" }, 300)
newlines[#newlines + 1] = " tail"
newlines[#newlines + 1] = "next"
measure("replace 300 touching cells with CRLF", { ("A"):rep(300) .. " tail", "next" },
  newlines, "A", "r<CR>", 300, { true, true }, "dos")
measure("delete 600 separated selections on 1 row", { ("aéX  "):rep(600) },
  { ("  "):rep(600) }, "aéX", '"_d', 600, { [600] = true })
