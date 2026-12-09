require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")

local function measure(label, lines, col, keys, check, setup)
  local samples = {}
  for trial = 1, 7 do
    vim.cmd.enew({ bang = true })
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    vim.api.nvim_win_set_cursor(0, { 1, col })
    if setup then
      setup()
    end
    local start = vim.uv.hrtime()
    vim.api.nvim_feedkeys(keys, "xt!", false)
    samples[trial] = (vim.uv.hrtime() - start) / 1e6
    check(helix.current_selection())
  end
  table.sort(samples)
  print(("%s %.3f ms"):format(label, samples[4]))
end

local function cursor_at(col)
  return function(selection)
    assert(vim.deep_equal(selection:primary():cursor(), { 1, col }))
  end
end

local long = ("éx"):rep(5000) .. "tail"
measure("Nearby find on a long Unicode line", { long }, 0, "fx", cursor_at(2))
measure("Miss across 300 short rows", vim.fn["repeat"]({ "aéx\t" }, 300), 0, "fz", cursor_at(1))
measure("Find 3,000 matches forward", { long }, 0, "3000fx", cursor_at(6000))
measure("Find 3,000 matches backward", { long }, #long - 1, "3000Fx", cursor_at(4002))
measure("Find across 300 selections on one line", { ("Aéxéxéx "):rep(300) }, 0, "3fx", function(selection)
  assert(selection:len() == 300 and selection:primary():text() == "Aéxéxéx")
end, function()
  helix.select_regex_matches("A")
end)
