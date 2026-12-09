require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")
local changes = 20
local original = {}
for row = 1, 120 do
  original[row] = ("AX%d éclair"):format(row)
end

local undo = arg[1] == "step" and ("u"):rep(changes) or changes .. "u"
local redo = arg[1] == "step" and ("U"):rep(changes) or changes .. "U"
local undo_samples, redo_samples = {}, {}
for trial = 1, 7 do
  vim.cmd.enew({ bang = true })
  vim.api.nvim_buf_set_lines(0, 0, -1, false, original)
  helix.select_whole_buffer()
  helix.select_regex_matches("AX[0-9]+")
  local before = vim.fn.changenr()
  for change = 1, changes do
    helix.set_selection_case(change % 2 == 1 and "lower" or "upper")
  end
  local after = vim.fn.changenr()
  assert(after == before + changes)

  local start = vim.uv.hrtime()
  vim.api.nvim_feedkeys(undo, "xt!", false)
  undo_samples[trial] = (vim.uv.hrtime() - start) / 1e6
  assert(vim.fn.changenr() == before and helix.current_selection():len() == #original)

  start = vim.uv.hrtime()
  vim.api.nvim_feedkeys(redo, "xt!", false)
  redo_samples[trial] = (vim.uv.hrtime() - start) / 1e6
  assert(vim.fn.changenr() == after and helix.current_selection():len() == #original)
  assert(vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), original))
end

table.sort(undo_samples)
table.sort(redo_samples)
io.stdout:write(("Undo 20 revisions with 120 selections %.3f ms\n"):format(undo_samples[4]))
io.stdout:write(("Redo 20 revisions with 120 selections %.3f ms\n"):format(redo_samples[4]))
