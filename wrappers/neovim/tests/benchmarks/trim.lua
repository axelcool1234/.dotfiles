require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")
local kept = "éclair 👩‍💻"

local function measure(label, lines)
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  local samples = {}
  for trial = 1, 7 do
    helix.select_whole_buffer()
    local start = vim.uv.hrtime()
    vim.api.nvim_feedkeys("_", "xt!", false)
    samples[trial] = (vim.uv.hrtime() - start) / 1e6
    assert(vim.deep_equal(helix.current_selection():texts(), { kept }))
  end
  table.sort(samples)
  print(("%s %.3f ms"):format(label, samples[4]))
end

local padding = (" "):rep(1800)
measure("Trim 3,600 spaces around a short line", { "", padding .. kept .. padding, "    ", "" })

padding = (" "):rep(50000)
measure("Trim 100,000 spaces on one line", { padding .. kept .. padding })

local lines = {}
for row = 1, 4001 do
  lines[row] = row == 2001 and kept or "    \t"
end
measure("Trim 4,000 whitespace-only rows", lines)
