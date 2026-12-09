local position = require("axelcool1234.helix.position")
local range_module = require("axelcool1234.helix.range")
local selection_module = require("axelcool1234.helix.selection")
local state_module = require("axelcool1234.helix.state")
local transaction_module = require("axelcool1234.helix.transaction")
local integer = require("axelcool1234.helix.integer")
local case = require("axelcool1234.helix.case")

local function assert_equal(actual, expected, label)
  if not vim.deep_equal(actual, expected) then
    error(label .. "\nexpected: " .. vim.inspect(expected) .. "\nactual:   " .. vim.inspect(actual))
  end
end

vim.cmd("enew!")
local buffer = vim.api.nvim_get_current_buf()
vim.bo[buffer].endofline = false
vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "∀x", "é👍🏽", "👨‍👩‍👧‍👦z", "🇺🇸q" })

assert_equal(integer.increment("0xff", 1), "0x100", "integer transforms should preserve radix semantics")
assert_equal(integer.increment("-001", 2), "001", "integer transforms should preserve signed padding")
assert_equal(integer.increment("-000", 1), "0001", "decimal zero should contribute its full original width")
assert_equal(integer.increment("9__9", 1), "10__0", "a carry across adjacent separators should finish")
assert_equal(integer.increment("+9", 1), "10", "decimal parsing should accept an explicit plus")
assert_equal(integer.increment("+000000000000009", 1), "10", "large padded decimals with explicit plus should use the same format")
assert_equal(integer.increment("0x+F", 1), "0x10", "radix parsing should accept an explicit plus after the prefix")
assert_equal(integer.increment("9007199254740992", 1), "9007199254740993", "large decimals should increment exactly")
assert_equal(case.upper("straße"), "STRASSE", "case transforms should support expanding Unicode mappings")
assert_equal(case.toggle("Éa"), "éA", "case toggling should operate on grapheme clusters")

do
  local scratch = vim.api.nvim_create_buf(false, true)
  vim.bo[scratch].endofline = false
  local whitespace = "\t\v\f\r \u{0085}\u{00A0}\u{1680}\u{2028}\u{2029}\u{202F}\u{205F}\u{3000}"
  for codepoint = 0x2000, 0x200A do
    whitespace = whitespace .. vim.fn.nr2char(codepoint)
  end
  vim.api.nvim_buf_set_lines(scratch, 0, -1, false, { whitespace, whitespace .. "界" .. whitespace, whitespace })
  local source = range_module.full_lines(scratch, 1, 3)
  local trimmed = source:reversed():trim()
  assert_equal(trimmed:text(), "界", "trim should remove Unicode White_Space across rows")
  assert_equal(trimmed:direction(), -1, "trim should keep direction even when only one grapheme survives")

  local kept = " \u{0301}\0\255\u{200B}\u{FEFF}"
  vim.api.nvim_buf_set_lines(scratch, 0, -1, false, { whitespace .. kept .. whitespace })
  source = range_module.full_lines(scratch, 1, 1)
  assert_equal(source:trim():text(), kept, "trim should keep full graphemes, raw bytes, and format characters")
  vim.api.nvim_buf_delete(scratch, { force = true })
end

vim.bo[buffer].tabstop = 4
local display_line = "\t界é"
assert_equal(position.grapheme_col_from_display_col(display_line, 4), 1, "the final display cell of a tab belongs to the tab")
assert_equal(position.grapheme_col_from_display_col(display_line, 6), 2, "the final display cell of a wide grapheme belongs to that grapheme")
assert_equal(position.grapheme_col_from_display_col(display_line, 8), 4, "display columns past the line land on its end cell")

do
  local scratch = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_call(scratch, function()
    local fragments = { "a", "界", "é", "👩‍💻", "🇺🇸", "\t", "\0", "\255", "́", "\u{200B}" }
    local function check(text, wanted)
      local expected = position.grapheme_col_from_display_col(text, wanted)
      local exact = position.display_col_from_grapheme_col(text, expected) == wanted and expected or nil
      assert_equal(position.grapheme_col_at_display_col(scratch, 1, wanted), expected, "native lookup must match the text column")
      assert_equal(position.exact_grapheme_col_at_display_col(scratch, 1, text, wanted), exact,
        "exact lookup must reject columns inside a glyph")
    end

    math.randomseed(71427)
    for trial = 1, 64 do
      local parts = {}
      for index = 1, math.random(132, 200) do
        parts[index] = fragments[math.random(#fragments)]
      end
      local text = table.concat(parts)
      vim.api.nvim_buf_set_lines(scratch, 0, -1, false, { text })
      vim.bo.tabstop = trial % 2 == 0 and 4 or 8
      vim.bo.vartabstop = trial % 4 == 0 and "3,5" or ""
      vim.wo.list = trial % 5 == 0
      vim.wo.wrap = trial % 3 ~= 0
      vim.wo.linebreak = trial % 8 == 0
      vim.wo.breakindent = trial % 16 == 0
      local width = position.display_width(text)
      for _, wanted in ipairs({ 0, 1, 12.5, width + 1, width + 20, vim.v.maxcol + 1 }) do
        check(text, wanted)
      end
      for _ = 1, 32 do
        check(text, math.random(1, width))
      end
    end

    vim.wo.wrap = false
    local text = ("a"):rep(180)
    vim.api.nvim_buf_set_lines(scratch, 0, -1, false, { text })
    local namespace = vim.api.nvim_create_namespace("position-test-display-columns")
    vim.api.nvim_buf_set_extmark(scratch, namespace, 0, 0, {
      virt_text = { { "virtual prefix " } },
      virt_text_pos = "inline",
    })
    assert(vim.fn.virtcol2col(0, 1, 35) ~= 35, "inline text should change the native screen lookup")
    check(text, 35)
    check(text, #text + 1)

    vim.wo.wrap = true
    vim.wo.showbreak = "+"
    check(text, 100)
  end)
  vim.api.nvim_buf_delete(scratch, { force = true })
end

do
  local scratch = vim.api.nvim_create_buf(false, true)
  local fragments = { "a", "界", "é", "👩‍💻", "🇺🇸", "\t", "\0", "\255" }
  math.randomseed(61273)
  for trial = 1, 120 do
    local rows, cells = {}, {}
    local final_newline = trial % 2 == 0
    for row = 1, math.random(2, 7) do
      local parts = {}
      for col = 1, math.random(0, 18) do
        parts[col] = fragments[math.random(#fragments)]
      end
      rows[row] = table.concat(parts)
      local text = (rows[row]:gsub("%z", "\n"))
      for col = 1, vim.fn.strchars(text, true) + 1 do
        cells[#cells + 1] = { row, col }
      end
    end
    if final_newline then
      cells[#cells + 1] = { #rows + 1, 1 }
    end
    vim.bo[scratch].endofline = final_newline
    vim.api.nvim_buf_set_lines(scratch, 0, -1, false, rows)
    for index, cell in ipairs(cells) do
      for _, offset in ipairs({ -#cells, -1, 0, 1, #cells, math.random(-#cells, #cells) }) do
        local expected = cells[math.max(1, math.min(#cells, index + offset))]
        assert_equal(position.offset_cell(scratch, cell, offset), expected, "horizontal offsets must follow the cell order")
      end
    end
  end
  vim.api.nvim_buf_delete(scratch, { force = true })
end

assert_equal(position.boundary_from_byte(buffer, vim.api.nvim_buf_line_count(buffer), 0), position.boundary(4, 2), "a byte range ending one row past the buffer should map to the EOF boundary")
local whole_buffer = range_module.from_byte_range(buffer, 0, 0, vim.api.nvim_buf_line_count(buffer), 0)
assert_equal(whole_buffer:text(), "∀x\né👍🏽\n👨‍👩‍👧‍👦z\n🇺🇸q", "one-past-buffer byte ranges should retain the complete final line")

local forall = range_module.from_span_cells(buffer, { 1, 1 }, { 1, 1 })
assert_equal({ forall:byte_range() }, { 0, 0, 0, 3 }, "a logical cell should convert to its complete UTF-8 range")
assert_equal(forall:text(), "∀", "the range should select the complete symbol")
local forall_cursor = range_module.cursor_cell(buffer, { 1, 1 })
assert_equal(forall:has_same_positions(forall_cursor), true, "a selected grapheme and cursor cell should compare equal")
local with_visual = range_module.from_span_cells(buffer, { 1, 1 }, { 1, 1 }, { visual_cursor = { 1, 2 } })
assert_equal(forall:has_same_positions(with_visual), false, "the visual endpoint should take precedence over the head")
with_visual.visual_cursor = { 1, 1 }
assert_equal(forall:has_same_positions(with_visual), true, "equal projected endpoints should compare equal")
with_visual.goal_display_col = 3
assert_equal(forall:has_same_positions(with_visual), false, "preferred columns should participate in comparison")

for row, expected in pairs({ [2] = "é", [3] = "👨‍👩‍👧‍👦", [4] = "🇺🇸" }) do
  local grapheme = range_module.from_span_cells(buffer, { row, 1 }, { row, 1 })
  assert_equal(grapheme:text(), expected, "one logical cell should select one grapheme cluster")
end

local multiline = range_module.from_span_cells(buffer, { 1, 2 }, { 2, 1 })
assert_equal(multiline:cursor(), { 2, 1 }, "forward ranges should expose the inward head cell")
assert_equal(multiline:anchor_cell(), { 1, 2 }, "forward ranges should preserve the anchor cell")
assert_equal(({ multiline:byte_range() })[1], 0, "half-open ranges should start on the anchor boundary")

local backward = range_module.from_span_cells(buffer, { 2, 2 }, { 1, 2 })
assert_equal(backward:direction(), -1, "backward ranges should retain direction")
assert_equal(backward:cursor(), { 1, 2 }, "backward ranges should expose the head-side cell")

local eof = range_module.from_span_cells(buffer, { 1, 1 }, { 4, 3 })
eof.visual_cursor = { 4, 3 }
local reversed_eof = eof:reversed()
assert_equal(reversed_eof:cursor(), { 1, 1 }, "reversing should move the visible cursor to the former anchor")
assert_equal(reversed_eof:anchor_cell(), { 4, 3 }, "reversing should preserve a synthetic EOF anchor")
local restored_eof = reversed_eof:reversed()
assert_equal(restored_eof:cursor(), { 4, 3 }, "reversing twice should restore a synthetic EOF cursor")
assert_equal(restored_eof:text(), eof:text(), "reversing should not alter the selected text")

local adjacent = selection_module.new(buffer, {
  range_module.from_span_cells(buffer, { 1, 1 }, { 1, 1 }),
  range_module.from_span_cells(buffer, { 1, 2 }, { 1, 2 }),
}, 1)
assert_equal(#adjacent.ranges, 2, "adjacent half-open ranges should not be merged")

local cursor = range_module.cursor_cell(buffer, { 1, 1 })
local insertion = range_module.empty(buffer, position.boundary_before_cell(buffer, { 1, 1 }))
assert_equal(cursor:text(), "∀", "cursor cells should select their complete grapheme")
assert_equal(cursor:is_cursor(), true, "one-cell ranges should render as cursors")
assert_equal(insertion:text(), "", "insertion points should be explicitly empty")
assert_equal(insertion:is_empty(), true, "empty ranges should remain distinct from cursor cells")

local adjacent_to_empty = selection_module.new(buffer, { insertion, adjacent.ranges[2] }, 2)
assert_equal(adjacent_to_empty:merge(true):texts(), { "∀x" }, "consecutive merge should cover the block cell of an insertion point")
local across_newline = selection_module.new(buffer, {
  adjacent.ranges[2],
  range_module.cursor_cell(buffer, { 1, 3 }),
  range_module.cursor_cell(buffer, { 2, 1 }),
}, 3)
assert_equal(across_newline:merge(true):texts(), { "x\né" }, "consecutive merge should join ranges across a selected newline")

local goal = range_module.from_span_cells(buffer, { 2, 2 }, { 2, 2 })
goal.goal_display_col = position.display_col(buffer, goal:cursor())
assert_equal(goal.goal_display_col, 2, "preferred visual columns should live on their range")

local edit = transaction_module.new(buffer)
edit:track_range(forall)
edit:replace(forall, "λ")
local result = edit:apply()
assert_equal(position.line_text(buffer, 1), "λx", "transactions should edit complete Unicode ranges")
assert_equal(result.ranges[1]:text(), "λ", "tracked ranges should map over replacements")

local selected = selection_module.new(buffer, {
  range_module.cursor_cell(buffer, { 1, 1 }),
  range_module.cursor_cell(buffer, { 1, 2 }),
}, 2)
local selection_edit = transaction_module.new(buffer)
selection_edit:track_selection(selected, { affinity = "inside" })
selection_edit:insert(position.boundary(1, 0), "Z")
local selection_result = selection_edit:apply().selection
assert_equal(selection_result.primary_index, 2, "transactions should retain the primary selection")
assert_equal(selection_result:primary():cursor(), { 1, 3 }, "transaction selections should track Unicode edits")

local function tracked_edge_text(affinity)
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "∀x" })
  local selected = range_module.from_span_cells(buffer, { 1, 1 }, { 1, 1 })
  local tracker = transaction_module.track_ranges(buffer, { selected }, { affinity = affinity })
  vim.api.nvim_buf_set_text(buffer, 0, 3, 0, 3, { "R" })
  vim.api.nvim_buf_set_text(buffer, 0, 0, 0, 0, { "L" })
  return tracker:resolve()[1]:text()
end

assert_equal(tracked_edge_text("inside"), "∀", "inside affinity should exclude insertions at both edges")
assert_equal(tracked_edge_text("outside"), "L∀R", "outside affinity should include insertions at both edges")
assert_equal(tracked_edge_text("before"), "L∀", "before affinity should keep both endpoints before insertions")
assert_equal(tracked_edge_text("after"), "∀R", "after affinity should keep both endpoints after insertions")

local tracker_namespace = vim.api.nvim_create_namespace("helix-test-tracker-fallback")
local tracked_source = selection_module.single(buffer, range_module.cursor_cell(buffer, { 1, 1 }))
local strict_tracker = transaction_module.track_selection(tracked_source, { namespace = tracker_namespace, fallback = false })
local fallback_tracker = transaction_module.track_selection(tracked_source, { namespace = tracker_namespace })
vim.api.nvim_buf_clear_namespace(buffer, tracker_namespace, 0, -1)
assert_equal(strict_tracker:resolve_selection(), nil, "a missing strict tracker should discard its selection")
assert_equal(fallback_tracker:resolve_selection(), tracked_source, "short-lived trackers should retain their existing fallback")

local point = position.boundary(1, 0)
local insertion = range_module.empty(buffer, point)
insertion.anchor.col = 1
assert_equal(insertion.head, point, "an insertion's anchor and head should remain independently owned")
local empty_span = selection_module.single(buffer, range_module.from_boundaries(buffer, point, point))
local empty_tracker = transaction_module.track_selection(empty_span, { fallback = false })
local restored_empty = empty_tracker:resolve_selection({ expand_collapsed = true })
assert_equal(restored_empty:primary():is_empty(), true, "an original point mark should stay empty during span restoration")

local view_state = state_module.new({ refresh_statusline = function() end })
vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "∀x" })
local first_win = vim.api.nvim_get_current_win()
view_state.set_preview_selection(selection_module.single(buffer, range_module.cursor_cell(buffer, { 1, 1 })), { keep_cursor = true })
local first_selection = view_state.current_selection()
first_selection:primary().anchor.col = 1
assert_equal(view_state.current_selection():primary():anchor_cell(), { 1, 1 }, "a caller's mutation should not change the saved range")
vim.api.nvim_win_set_cursor(0, { 1, 0 })
local first_snapshot = view_state.capture_snapshot()
vim.api.nvim_win_set_cursor(0, { 1, 3 })
assert_equal(view_state.matches_snapshot(first_snapshot), true, "jump comparisons should use the retained selection")
assert_equal(view_state.matches_snapshot(first_snapshot, true), false, "formatting should also compare the actual cursor")
view_state.enter_extend_mode()
assert_equal(view_state.matches_snapshot(first_snapshot), false, "snapshot comparison should catch mode changes")
view_state.exit_extend_mode()
vim.cmd("vsplit")
local second_win = vim.api.nvim_get_current_win()
view_state.set_preview_selection(selection_module.single(buffer, range_module.cursor_cell(buffer, { 1, 2 })), { keep_cursor = true })
assert_equal(view_state.current_selection():primary():cursor(), { 1, 2 }, "the second view should start on its own cursor")

local insert = transaction_module.new(buffer)
insert:insert(position.boundary(1, 0), "Z")
insert:apply()
assert_equal(view_state.selection_for_view(first_win):primary():cursor(), { 1, 2 }, "the first view should track its own selection")
assert_equal(view_state.selection_for_view(second_win):primary():cursor(), { 1, 3 }, "the second view should track its own selection")
vim.cmd("close!")
view_state.forget_view(second_win)
view_state.forget_view(first_win)

local function check_view_tracking()
  vim.cmd("enew!")
  local tracked_buffer = vim.api.nvim_get_current_buf()
  vim.bo[tracked_buffer].endofline = true
  vim.api.nvim_buf_set_lines(tracked_buffer, 0, -1, false, { "界x", "é👍🏽", "🇺🇸z" })
  local source = selection_module.new(tracked_buffer, {
    range_module.from_span_cells(tracked_buffer, { 1, 2 }, { 1, 1 }, { visual_cursor = { 1, 1 } }),
    range_module.empty(tracked_buffer, position.boundary(2, 1)),
    range_module.full_lines(tracked_buffer, 3, 3),
  }, 2)
  local tracker = transaction_module.track_selection(source, { affinity = "inside" })
  view_state.set_preview_selection(source)

  local seed = 3817
  local function pick(limit)
    seed = seed * 48271 % 2147483647
    return seed % limit + 1
  end

  local function check(step)
    local expected = tracker:resolve_selection({ keep = true, strict = true })
    assert_equal(view_state.preview_selection(), expected, ("tracked ranges at step %d"):format(step))
    assert_equal(view_state.capture_snapshot().selection, expected, ("snapshot at step %d"):format(step))
    assert_equal(view_state.matches_snapshot(view_state.capture_snapshot(), true), true, ("live comparison at step %d"):format(step))
  end

  check(0)
  vim.bo[tracked_buffer].endofline = false
  check(1)
  vim.bo[tracked_buffer].endofline = true
  check(2)

  local replacements = { "", "x", "中", "é", "👩‍💻" }
  for step = 3, 50 do
    local row = pick(3)
    local line = position.line_text(tracked_buffer, row)
    local column = pick(position.grapheme_count(line) + 1)
    local first = position.byte_col0_from_grapheme_col(line, column)
    local last = position.byte_col0_from_grapheme_col(line, column + pick(2) - 1)
    vim.go.undolevels = vim.go.undolevels
    vim.api.nvim_buf_set_text(tracked_buffer, row - 1, first, row - 1, last, { replacements[pick(#replacements)] })
    check(step)
    if step % 8 == 0 then
      vim.cmd("silent undo")
      check(step)
      vim.cmd("silent redo")
      check(step)
    end
  end
  tracker:clear()
  view_state.clear_preview()
end

check_view_tracking()

do
  vim.cmd("enew!")
  local tracked_buffer = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(tracked_buffer, 0, -1, false, { "界xλz" })
  local ranges = {}
  for col = 1, 4 do
    ranges[col] = range_module.cursor_cell(tracked_buffer, { 1, col })
  end
  view_state.set_preview_selection(selection_module.new(tracked_buffer, ranges, 2))
  local saved = view_state.view_selections[vim.api.nvim_get_current_win()]
  local tracker = saved[tracked_buffer].tracker
  local function advance(index, length)
    return index % length + 1
  end

  view_state.change_preview_primary(advance)
  assert_equal(saved[tracked_buffer].tracker, tracker, "an unchanged buffer should reuse its tracker")
  assert_equal(tracker.primary_index, 3, "the tracked primary should follow the active selection")
  assert_equal(view_state.primary_range():text(), "λ", "the new primary should resolve at its original grapheme")

  local tick = vim.api.nvim_buf_get_changedtick(tracked_buffer)
  vim.bo[tracked_buffer].endofline = not vim.bo[tracked_buffer].endofline
  assert_equal(vim.api.nvim_buf_get_changedtick(tracked_buffer), tick, "endofline can change without a text edit")
  view_state.change_preview_primary(advance)
  assert(saved[tracked_buffer].tracker ~= tracker, "a final newline change should rebase the tracker")
  tracker = saved[tracked_buffer].tracker
  view_state.change_preview_primary(function() return 3 end)

  vim.api.nvim_buf_set_text(tracked_buffer, 0, 0, 0, #"界x", { "" })
  assert_equal(view_state.current_selection():texts(), { "λ", "z" }, "editing across several ranges can merge them")
  view_state.change_preview_primary(advance)
  assert(saved[tracked_buffer].tracker ~= tracker, "rotation after a merge should install a tracker in the new range order")
  assert_equal(view_state.current_selection().primary_index, 2, "the new index should refer to the remaining ranges")
  vim.api.nvim_buf_set_text(tracked_buffer, 0, 0, 0, 0, { "Ω" })
  assert_equal(view_state.primary_range():text(), "z", "the primary should keep tracking through another edit")
  view_state.clear_preview()
end

vim.cmd("enew!")
buffer = vim.api.nvim_get_current_buf()
vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "∀" })
vim.bo[buffer].endofline = true
local final_newline = range_module.cursor_cell(buffer, { 1, 2 })
local after_newline = final_newline:to()
assert_equal(final_newline:text(), "\n", "the final newline should be a selectable cell")
assert_equal(after_newline, position.boundary(2, 0), "EOF should follow the final newline")
assert_equal({ position.boundary_to_byte(buffer, after_newline) }, { 0, 3 }, "text APIs should receive the physical endpoint")
assert_equal({ position.boundary_to_extmark(buffer, after_newline) }, { 1, 0 }, "extmarks should distinguish EOF from the final newline")

local append = transaction_module.new(buffer)
local appended = append:track_insertion(after_newline)
append:insert(after_newline, "β\n")
assert_equal(append:apply().ranges[appended]:text(), "β\n", "inserting at EOF should preserve the preceding newline")
assert_equal(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), { "∀", "β" }, "EOF insertion should add a physical line")
assert_equal(vim.bo[buffer].endofline, true, "an EOF insertion ending in LF should keep the final newline")

local replace = transaction_module.new(buffer)
replace:replace(range_module.from_boundaries(buffer, position.boundary(2, 0), position.boundary(3, 0)), { "\0", "", "" })
replace:apply()
assert_equal(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), { "∀", "\0", "" }, "replacing through EOF should preserve NUL and a blank line")
assert_equal(vim.bo[buffer].endofline, true, "replacing through EOF should preserve its final newline")

vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "ab" })
vim.bo[buffer].endofline = false
local adjacent = transaction_module.new(buffer)
adjacent:replace(range_module.cursor_cell(buffer, { 1, 1 }), "́")
adjacent:replace(range_module.cursor_cell(buffer, { 1, 2 }), "́")
adjacent:apply()
assert_equal(position.line_text(buffer, 1), "́́", "an adjacent edit should use its original byte span")

vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "∀" })
vim.bo[buffer].endofline = true
local newline = range_module.cursor_cell(buffer, { 1, 2 })
local joined = transaction_module.new(buffer)
joined:replace(newline, "·")
joined:insert(newline:to(), "β\n")
joined:apply()
assert_equal(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), { "∀·β" }, "an EOF insertion can materialize an earlier edit's end row")
assert_equal(vim.bo[buffer].endofline, true, "the new final newline should survive the earlier replacement")

print("selection-model-tests-ok")
