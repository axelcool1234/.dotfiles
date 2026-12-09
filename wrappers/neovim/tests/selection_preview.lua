require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")

local columns = vim.o.columns
local display = vim.o.display
local highlights = {}
for _, group in ipairs({ "Visual", "Cursor" }) do
  highlights[group] = vim.api.nvim_get_hl(0, { name = group, link = true })
end

local function attr(win, column)
  local screen = vim.fn.screenpos(win, 1, column)
  assert(screen.row > 0 and screen.col > 0, "test cell must be visible")
  return vim.fn.screenattr(screen.row, screen.col)
end

vim.cmd.tabnew()
local tab = vim.api.nvim_get_current_tabpage()
local ok, err = xpcall(function()
  vim.o.columns = 120
  vim.bo.filetype = "text"
  vim.bo.syntax = ""
  vim.wo.cursorline = false
  vim.wo.wrap = false
  vim.wo.spell = false
  vim.api.nvim_set_hl(0, "Visual", { bg = "#e6aa88", fg = "#000000" })
  vim.api.nvim_set_hl(0, "Cursor", { bg = "#e6aa55", fg = "#000000" })
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "abc SELECT xyz CURSOR" })
  local left = vim.api.nvim_get_current_win()
  vim.cmd("botright vsplit")
  local right = vim.api.nvim_get_current_win()

  helix.select_regex_matches("SELECT|CURSOR")
  vim.cmd.redraw({ bang = true })
  assert(attr(right, 7) ~= attr(right, 1), "the active split should draw the selection")
  assert(attr(right, 21) ~= attr(right, 20), "the active split should draw the secondary cursor")
  assert(attr(left, 7) == attr(left, 1), "the inactive split should show the original text")
  assert(attr(left, 21) == attr(left, 1), "the secondary cursor should stay in the active split")

  local namespaces = vim.api.nvim_get_namespaces()
  local highlight_marks = vim.api.nvim_buf_get_extmarks(0, namespaces["axelcool1234-helix-selection"], 0, -1, {})
  local secondary = vim.api.nvim_buf_get_extmarks(0, namespaces["axelcool1234-helix-cursor"], 0, -1, {})
  helix.rotate_selections("forward")
  local moved = vim.api.nvim_buf_get_extmarks(0, namespaces["axelcool1234-helix-cursor"], 0, -1, {})
  assert(#moved == 1 and moved[1][1] == secondary[1][1] and moved[1][3] == 9,
    "changing the primary should move the same secondary extmark")
  assert(vim.deep_equal(vim.api.nvim_buf_get_extmarks(0, namespaces["axelcool1234-helix-selection"], 0, -1, {}), highlight_marks),
    "changing the primary should keep both highlight extmarks")
  vim.cmd.redraw({ bang = true })
  assert(attr(right, 10) ~= attr(right, 9), "the old primary should now have a cursor overlay")
  assert(attr(left, 10) == attr(left, 1), "the moved cursor should stay in the focused split")

  vim.api.nvim_set_current_win(left)
  helix.select_regex_matches("xyz")
  vim.cmd.redraw({ bang = true })
  assert(attr(left, 13) ~= attr(left, 1), "the selection should follow focus to the other split")
  assert(attr(right, 13) == attr(right, 1), "the previously active split should use its normal highlighting")

  vim.api.nvim_set_current_win(right)
  vim.cmd.redraw({ bang = true })
  assert(attr(right, 7) ~= attr(right, 1), "returning to the split should restore its own selection")
  assert(attr(left, 7) == attr(left, 1), "the restored selection should stay in its own split")
  assert(helix.current_selection().primary_index == 2, "returning to the split should restore its new primary")

  helix.keep_primary_selection_or_cursor()
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "a\0x", "a\0y" })
  for _, setting in ipairs({ { "", "^@" }, { "uhex", "<00>" } }) do
    vim.o.display = setting[1]
    vim.api.nvim_win_set_cursor(0, { 1, 1 })
    helix.copy_selection_on_adjacent_line(1, 1)
    local cursors = vim.api.nvim_get_namespaces()["axelcool1234-helix-cursor"]
    local marks = vim.api.nvim_buf_get_extmarks(0, cursors, 0, -1, { details = true })
    assert(#marks == 1 and marks[1][2] == 0 and marks[1][3] == 1 and marks[1][4].end_col == 2,
      "the secondary cursor should span the NUL byte")
    assert(marks[1][4].virt_text[1][1] == setting[2], "the cursor should overlay the native escaped NUL")
    helix.keep_primary_selection_or_cursor()
  end

  vim.o.display = ""
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "a\0x", "a\0y", "a\0z" })
  vim.api.nvim_win_set_cursor(0, { 1, 1 })
  helix.copy_selection_on_adjacent_line(1, 2)
  vim.o.display = "uhex"
  helix.rotate_selections("forward")
  local refreshed = vim.api.nvim_buf_get_extmarks(0, namespaces["axelcool1234-helix-cursor"], 0, -1, { details = true })
  assert(#refreshed == 2, "three selections should have two secondary cursors")
  for _, mark in ipairs(refreshed) do
    assert(mark[4].virt_text[1][1] == "<00>", "changing the primary should refresh display-dependent cursor text")
  end
  helix.keep_primary_selection_or_cursor()
end, debug.traceback)

vim.api.nvim_set_current_tabpage(tab)
vim.cmd.tabclose({ bang = true })
vim.o.columns = columns
vim.o.display = display
for group, definition in pairs(highlights) do
  vim.api.nvim_set_hl(0, group, definition)
end
assert(ok, err)
print("selection-preview-tests-ok")
