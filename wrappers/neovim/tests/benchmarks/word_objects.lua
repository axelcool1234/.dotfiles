require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")

local function measure(label, word, targets)
  local samples = {}
  for trial = 1, 7 do
    vim.cmd.enew({ bang = true })
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { word .. " tail" })
    if targets then
      helix.select_whole_buffer()
      helix.select_regex_matches("A")
      assert(helix.current_selection():len() == targets)
    end
    local start = vim.uv.hrtime()
    vim.api.nvim_feedkeys("miw", "xt!", false)
    samples[trial] = (vim.uv.hrtime() - start) / 1e6
    assert(vim.deep_equal(helix.current_selection():texts(), { word }))
  end
  table.sort(samples)
  print(("%s %.3f ms"):format(label, samples[4]))
end

measure("One cursor in a short word", "éclair")
measure("One cursor in 6,000 composed graphemes", ("é"):rep(6000))
measure("120 cursors inside a 2,400-character word", ("A" .. ("c"):rep(19)):rep(120), 120)
