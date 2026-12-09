require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")
local buffer = vim.api.nvim_get_current_buf()
local namespace = vim.api.nvim_create_namespace("helix-diagnostic-benchmark")
local diagnostic_count = 1200
vim.diagnostic.open_float = function() end

for _, selection_count in ipairs({ 1, 100 }) do
  local lines, diagnostics = {}, {}
  for row = 1, diagnostic_count do
    lines[row] = (row <= selection_count and "spot" or "text") .. " é👩‍💻 a b c"
    diagnostics[row] = { lnum = row - 1, col = #lines[row] - 1, message = "fixture" }
  end
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
  vim.diagnostic.set(namespace, buffer, diagnostics, { virtual_text = false, signs = false, underline = false })

  local samples = {}
  for trial = 1, 7 do
    helix.select_whole_buffer()
    helix.select_regex_matches("spot")
    assert(helix.current_selection():len() == selection_count)
    local start = vim.uv.hrtime()
    vim.api.nvim_feedkeys("3]d", "xt!", false)
    samples[trial] = (vim.uv.hrtime() - start) / 1e6
    local current = helix.current_selection()
    assert(current:len() == selection_count and current:primary():text() == "c")
  end
  table.sort(samples)
  print(("%d selections, %d diagnostics, 3]d: %.3f ms"):format(selection_count, diagnostic_count, samples[4]))
end

-- Older wrappers apply a counted repeat twice. Use separate repeats there
-- to exercise the same number of navigation steps.
local repeat_keys = vim.keycode(arg[1] == "separate" and ("<M-.>"):rep(12) or "12<M-.>")
local repeated = {}
for trial = 1, 7 do
  helix.select_whole_buffer()
  helix.select_regex_matches("spot")
  helix.keep_primary_selection_or_cursor()
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.api.nvim_feedkeys("]d", "xt!", false)
  assert(helix.primary_range():cursor()[1] == 1)
  local start = vim.uv.hrtime()
  vim.api.nvim_feedkeys(repeat_keys, "xt!", false)
  repeated[trial] = (vim.uv.hrtime() - start) / 1e6
  assert(helix.primary_range():cursor()[1] == 13)
end
table.sort(repeated)
print(("12 repeat steps, %d diagnostics: %.3f ms"):format(diagnostic_count, repeated[4]))
