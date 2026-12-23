require("axelcool1234")
require("axelcool1234.remaps")
vim.cmd.runtime("after/plugin/lualine.lua")
if #vim.api.nvim_get_autocmds({ event = "User", pattern = "LeanInfoviewGoTo" }) == 0 then
  vim.cmd.runtime("after/plugin/lean.lua")
end

local helix = require("axelcool1234.helix")
local pickers = require("axelcool1234.pickers")
local position = require("axelcool1234.helix.position")
local range_module = require("axelcool1234.helix.range")
local state_module = require("axelcool1234.helix.state")
local test_dir = vim.fs.dirname(debug.getinfo(1, "S").source:sub(2))
local headless_insert = dofile(vim.fs.joinpath(test_dir, "support", "headless_insert.lua"))

local function assert_equal(actual, expected, label)
  if not vim.deep_equal(actual, expected) then
    error(label .. "\nexpected: " .. vim.inspect(expected) .. "\nactual:   " .. vim.inspect(actual))
  end
end

local function reset_case(lines, row, col0)
  local esc = vim.api.nvim_replace_termcodes("<Esc>", true, false, true)
  vim.api.nvim_feedkeys(esc, "xt", false)
  vim.wait(50)
  vim.cmd("enew!")
  vim.bo.filetype = "text"
  vim.bo.endofline = false
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  vim.api.nvim_win_set_cursor(0, { row, col0 })
end

local function with_fresh_jumplist_tab(run)
  vim.cmd("tabnew")
  local ok, err = xpcall(run, debug.traceback)
  vim.cmd("tabclose!")
  if not ok then
    error(err)
  end
end

local function jumplist_items()
  return helix.jumplist_items()
end

local function assert_jumplist_push(reason, label, action)
  local before = jumplist_items()
  action()
  local after = jumplist_items()
  assert_equal(#after, #before + 1, label .. " should add one jumplist entry")
  assert_equal(after[1].reason, reason, label .. " should record the expected jumplist reason")
end

local function assert_no_jumplist_push(label, action)
  local before = jumplist_items()
  action()
  assert_equal(#jumplist_items(), #before, label .. " should not add a jumplist entry")
end

local function with_stubbed_lsp_location_request(method, run)
  local original = vim.lsp.buf[method]
  local request_opts
  vim.lsp.buf[method] = function(first, second)
    request_opts = second or first
  end

  local ok, err = xpcall(function()
    run(function()
      return request_opts
    end)
  end, debug.traceback)
  vim.lsp.buf[method] = original
  if not ok then
    error(err)
  end
end

local function with_stubbed_telescope_builtin(name, run)
  local builtin = require("telescope.builtin")
  local original = builtin[name]
  local picker_opts
  builtin[name] = function(opts)
    picker_opts = opts
  end

  local ok, err = xpcall(function()
    run(function()
      return picker_opts
    end)
  end, debug.traceback)
  builtin[name] = original
  require("telescope.actions")._clear()
  if not ok then
    error(err)
  end
end

local function with_stubbed_input(value, run)
  local original_input = vim.fn.input
  vim.fn.input = function()
    return value
  end

  local ok, err = xpcall(run, debug.traceback)
  vim.fn.input = original_input
  if not ok then
    error(err)
  end
end

local function with_stubbed_hunks(hunks, run)
  local signs = require("gitsigns")
  local original = signs.get_hunks
  signs.get_hunks = function()
    return hunks
  end
  local ok, err = xpcall(run, debug.traceback)
  signs.get_hunks = original
  if not ok then
    error(err)
  end
end

local function with_stubbed_getcharstr(values, run)
  local original_getcharstr = vim.fn.getcharstr
  local queue = type(values) == "table" and vim.deepcopy(values) or { values }
  vim.fn.getcharstr = function()
    local next_value = queue[1]
    table.remove(queue, 1)
    return next_value
  end

  local ok, err = xpcall(run, debug.traceback)
  vim.fn.getcharstr = original_getcharstr
  if not ok then
    error(err)
  end
end

local function start_treesitter(filetype)
  vim.bo.filetype = filetype
  pcall(vim.treesitter.start, 0, filetype)
end

local function all_cursor_positions()
  local primary = vim.api.nvim_win_get_cursor(0)
  local positions = { { primary[1], primary[2] + 1 } }
  local ns = vim.api.nvim_get_namespaces()["axelcool1234-helix-cursor"]
  if not ns then
    return positions
  end

  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {})) do
    positions[#positions + 1] = { mark[2] + 1, mark[3] + 1 }
  end

  local native = vim.api.nvim_create_namespace("nvim.multicursor")
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, native, 0, -1, {})) do
    positions[#positions + 1] = { mark[2] + 1, mark[3] + 1 }
  end

  table.sort(positions, function(left, right)
    if left[1] == right[1] then
      return left[2] < right[2]
    end
    return left[1] < right[1]
  end)

  return positions
end

local function primary_selection_range()
  local ns = vim.api.nvim_get_namespaces()["axelcool1234-helix-selection"]
  if not ns then
    return nil
  end

  local marks = vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })
  if #marks == 0 then
    return nil
  end

  local mark = marks[1]
  return {
    start_row = mark[2] + 1,
    start_col = mark[3] + 1,
    end_row = mark[4].end_row + 1,
    end_col = mark[4].end_col,
  }
end

local function current_lines()
  return vim.api.nvim_buf_get_lines(0, 0, -1, false)
end

local function assert_primary_cursor_synced(label)
  local entry = helix.primary_range()
  assert(entry, label .. " should retain a primary selection entry")
  assert_equal(entry:cursor(), state_module.current_pos_1indexed(), label .. " should keep logical and real cursors synchronized")
end

local function capture_echo(thunk, wait_ms)
  local original = vim.api.nvim_echo
  local seen = {}

  vim.api.nvim_echo = function(chunks, history, opts)
    local parts = {}
    for _, chunk in ipairs(chunks or {}) do
      parts[#parts + 1] = chunk[1]
    end
    seen[#seen + 1] = table.concat(parts, "")
    return original(chunks, history, opts)
  end

  local ok, result = pcall(thunk)
  if wait_ms and wait_ms > 0 then
    vim.wait(wait_ms)
  end
  vim.api.nvim_echo = original
  if not ok then
    error(result)
  end

  return seen, result
end

local function feed(keys)
  local termcodes = vim.api.nvim_replace_termcodes(keys, true, false, true)
  vim.api.nvim_feedkeys(termcodes, "xt", false)
  vim.wait(150)
end

local function feed_deferred(keys, delay_ms, wait_ms)
  local termcodes = vim.api.nvim_replace_termcodes(keys, true, false, true)
  vim.defer_fn(function()
    vim.api.nvim_feedkeys(termcodes, "xt", false)
  end, delay_ms or 20)
  vim.wait(wait_ms or 400)
end

local function selection_texts()
  local ns = vim.api.nvim_get_namespaces()["axelcool1234-helix-selection"]
  if not ns then
    return {}
  end

  local texts = {}
  local buffer = vim.api.nvim_get_current_buf()
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })) do
    local range = range_module.from_byte_range(buffer, mark[2], mark[3], mark[4].end_row, mark[4].end_col)
    texts[#texts + 1] = range:text()
  end

  return texts
end

local function which_key_entry(name)
  for _, entry in ipairs(helix.which_key_registers()) do
    if entry[1] == name then
      return entry
    end
  end

  return nil
end

local function which_key_item(name)
  for _, item in ipairs(helix.which_key_register_items()) do
    if item.key == name then
      return item
    end
  end

  return nil
end

local function leave_single_preview_active()
  helix.toggle_select_mode()
  helix.toggle_select_mode()
end

local simulate_headless_insert = headless_insert.simulate
local finish_headless_insert = headless_insert.finish

local cases = {
  {
    name = "picker locations preserve destination ranges",
    run = function()
      reset_case({ "abcdef" }, 1, 0)
      helix.select_picker_location({ lnum = 1, col = 2, end_lnum = 1, end_col = 5 })
      assert_equal(selection_texts(), { "bcd" }, "LSP and diagnostic picker targets should retain their full range")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 1 }, "LSP destination cursor should rest at the range start")
    end,
  },
  {
    name = "picker line targets select the complete line",
    run = function()
      reset_case({ "alpha", "beta" }, 1, 0)
      helix.select_picker_location({ lnum = 1, col = 2 }, true)
      assert_equal(selection_texts(), { "alpha\n" }, "global-search targets should select the complete matched line")
    end,
  },
  {
    name = "picker points with omitted quickfix endpoints select one grapheme",
    run = function()
      reset_case({ "before", "a文cd" }, 1, 0)
      helix.select_picker_location({ lnum = 2, col = 2, end_lnum = 0, end_col = 0 })
      assert_equal(selection_texts(), { "文" }, "quickfix uses zero when no end column is supplied")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 2, 1 }, "position the cursor at the reported byte")
    end,
  },
  {
    name = "buffer round trips preserve Helix selections",
    run = function()
      reset_case({ "alpha beta" }, 1, 0)
      local first = vim.api.nvim_get_current_buf()
      helix.select_regex_matches("alpha|beta")
      local second = vim.api.nvim_create_buf(true, false)
      vim.api.nvim_buf_set_lines(second, 0, -1, false, { "other" })
      vim.api.nvim_set_current_buf(second)
      vim.api.nvim_set_current_buf(first)
      assert_equal(selection_texts(), { "alpha", "beta" }, "switching back should restore the view's saved selections")
      vim.api.nvim_buf_delete(second, { force = true })
    end,
  },
  {
    name = "inactive view selections track intervening buffer edits",
    run = function()
      reset_case({ "alpha beta" }, 1, 6)
      local first = vim.api.nvim_get_current_buf()
      helix.toggle_select_mode()
      helix.normal_motion("l")()
      helix.normal_motion("l")()
      helix.normal_motion("l")()
      helix.normal_motion("l")()
      local second = vim.api.nvim_create_buf(true, false)
      vim.api.nvim_buf_set_lines(second, 0, -1, false, { "other" })
      vim.api.nvim_set_current_buf(second)

      vim.api.nvim_buf_set_text(first, 0, 0, 0, 0, { "prefix " })
      vim.api.nvim_set_current_buf(first)
      assert_equal(selection_texts(), { "beta" }, "inactive selections should follow edits made before them")
      vim.api.nvim_buf_delete(second, { force = true })
    end,
  },
  {
    name = "split views clone selections and their jumplist",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "alpha beta" }, 1, 0)
        local source_buffer = vim.api.nvim_get_current_buf()
        local other_buffer = vim.api.nvim_create_buf(true, false)
        vim.api.nvim_buf_set_lines(other_buffer, 0, -1, false, { "other record" })
        vim.api.nvim_set_current_buf(other_buffer)
        helix.select_whole_buffer()
        helix.select_regex_matches("record")
        vim.api.nvim_set_current_buf(source_buffer)

        helix.select_whole_buffer()
        helix.select_regex_matches("alpha|beta")
        helix.save_selection_to_jumplist()
        local source_win = vim.api.nvim_get_current_win()

        helix.split_current_view("vertical")
        local target_win = vim.api.nvim_get_current_win()
        assert_equal(selection_texts(), { "alpha", "beta" }, "the new view should clone the source selections")
        assert_equal(#jumplist_items(), 1, "the new view should clone the source jumplist")
        vim.api.nvim_set_current_buf(other_buffer)
        assert_equal(selection_texts(), { "record" }, "the new view should also clone the inactive buffer's selections")

        vim.api.nvim_set_current_win(source_win)
        assert_equal(selection_texts(), { "alpha", "beta" }, "the source view should retain its selections")
        assert_equal(#jumplist_items(), 1, "the source view should retain its jumplist")
        vim.api.nvim_win_close(target_win, true)
        vim.api.nvim_buf_delete(other_buffer, { force = true })
      end)
    end,
  },
  {
    name = "line-bound selection operations match Helix",
    run = function()
      reset_case({ "alpha", "beta", "gamma-long" }, 2, 1)
      helix.extend_to_line_bounds()
      assert_equal(selection_texts(), { "beta\n" }, "X should select the whole current line")

      helix.toggle_select_mode()
      helix.normal_motion("j")()
      helix.shrink_to_line_bounds()
      assert_equal(selection_texts(), { "beta\n" }, "alt-x should discard incomplete edge lines")
    end,
  },
  {
    name = "shrinking line bounds handles partial rows and an unterminated final row",
    run = function()
      reset_case({ "abc", "def" }, 1, 1)
      feed("vj<M-x>")
      assert_equal(helix.current_selection():texts(), { "d" }, "a selection with no complete lines should collapse to the next row")
      assert_equal(helix.primary_range():cursor(), { 2, 1 }, "the cursor should land on the first cell of that row")

      reset_case({ "abc", "last" }, 1, 1)
      helix.select_regex_matches([[bc\nlast]])
      helix.shrink_to_line_bounds()
      assert_equal(selection_texts(), { "last" }, "an unterminated final row can still be fully selected")
    end,
  },
  {
    name = "counted shifts keep disjoint selections and undo as one change",
    run = function()
      reset_case({ "TAG one", "keep", "TAG TAG" }, 1, 0)
      vim.bo.expandtab = true
      vim.bo.shiftwidth = 2
      helix.select_regex_matches("TAG")
      feed("2>")
      assert_equal(current_lines(), { "    TAG one", "keep", "    TAG TAG" }, "each selected row should shift once per count")
      assert_equal(selection_texts(), { "TAG", "TAG", "TAG" }, "the indent should leave the selections on their original text")
      helix.undo()
      assert_equal(current_lines(), { "TAG one", "keep", "TAG TAG" }, "one undo should restore all shifted rows")
      assert_equal(selection_texts(), { "TAG", "TAG", "TAG" }, "undo should restore the original selections")
    end,
  },
  {
    name = "counted shifts preserve indent accumulated in previous steps",
    run = function()
      reset_case({ "a" }, 1, 0)
      vim.bo.expandtab = false
      vim.bo.preserveindent = true
      vim.bo.shiftwidth = 2
      vim.bo.tabstop = 4
      feed("2>")
      assert_equal(current_lines(), { "  \ta" }, "preserveindent should retain the spaces from the first shift")
    end,
  },
  {
    name = "linewise shifts keep their direction in right-to-left windows",
    run = function()
      reset_case({ "abc" }, 1, 0)
      vim.bo.expandtab = true
      vim.bo.shiftwidth = 2
      local previous = vim.wo.rightleft
      vim.wo.rightleft = true
      helix.shift_right()
      vim.wo.rightleft = previous
      assert_equal(current_lines(), { "  abc" }, "shift right should add indentation in a mirrored window")
    end,
  },
  {
    name = "right shift skips rows containing only whitespace",
    run = function()
      reset_case({ "first", "  \t", "\u{3000}", "", "    last" }, 1, 0)
      vim.bo.expandtab = true
      vim.bo.shiftwidth = 4
      feed("v%2>")
      assert_equal(current_lines(), { "        first", "  \t", "\u{3000}", "", "            last" },
        "counted indent should leave ASCII and Unicode blank rows alone")
      assert_equal(vim.g.helix_mode_label, "NORMAL", "right shift should exit Select mode")
    end,
  },
  {
    name = "selection merge split and primary removal operations",
    run = function()
      reset_case({ "alpha beta gamma" }, 1, 0)
      helix.select_regex_matches("alpha|gamma")
      helix.merge_selections(false)
      assert_equal(selection_texts(), { "alpha beta gamma" }, "alt-minus should merge the first through last selection")

      helix.split_selection_by_regex(" ")
      assert_equal(selection_texts(), { "alpha", "beta", "gamma" }, "S should split selections around regex matches")
      helix.remove_primary_selection()
      assert_equal(#selection_texts(), 2, "alt-comma should remove exactly the primary selection")
    end,
  },
  {
    name = "case commands and joins operate on selections",
    run = function()
      reset_case({ "alpha", "  beta" }, 1, 0)
      helix.extend_to_line_bounds()
      helix.set_selection_case("upper")
      assert_equal(current_lines(), { "ALPHA", "  beta" }, "backtick case commands should transform selected text")
      helix.join_selections(false)
      assert_equal(current_lines(), { "ALPHA beta" }, "J should join selected and following lines")
    end,
  },
  {
    name = "joins remove matching comment leaders and alt-J selects inserted spaces",
    run = function()
      reset_case({ "-- one", "  -- two", "-- three" }, 1, 0)
      vim.bo.commentstring = "-- %s"
      helix.extend_to_line_bounds()
      helix.join_selections(false)
      assert_equal(current_lines(), { "-- one two", "-- three" }, "J should remove a repeated line-comment leader")

      helix.join_selections(true)
      assert_equal(current_lines(), { "-- one two three" }, "alt-J should use the same comment-aware join")
      assert_equal(all_cursor_positions(), { { 1, 11 } }, "alt-J should place its selection on the inserted separator")

      reset_case({ "/// one", "/// two" }, 1, 0)
      vim.bo.commentstring = "// %s"
      vim.bo.comments = ":///,://"
      helix.join_selections(false)
      assert_equal(current_lines(), { "/// one two" }, "J should prefer the longest matching line-comment leader")
    end,
  },
  {
    name = "joins preserve Select mode and restore the final newline through history",
    run = function()
      reset_case({ "join é" }, 1, 0)
      vim.bo.endofline = true
      feed("vlJ")
      assert_equal(vim.bo.endofline, false, "J should join the last line to its virtual successor")
      assert_equal(selection_texts(), { "jo" }, "joining the final newline should keep the selection")
      assert_equal(vim.g.helix_mode_label, "SELECT", "J should keep Select mode active")
      feed("u")
      assert_equal(vim.bo.endofline, true, "undo should restore the final newline")
      feed("U")
      assert_equal(vim.bo.endofline, false, "redo should remove the final newline again")
      assert_equal(vim.g.helix_mode_label, "SELECT", "undo and redo should keep Select mode active")
    end,
  },
  {
    name = "joining through a blank row maps selection edges and native extmarks",
    run = function()
      reset_case({ "join 界 ", " ", " é", "tail" }, 1, 0)
      local namespace = vim.api.nvim_create_namespace("helix-test-join")
      local mark = vim.api.nvim_buf_set_extmark(0, namespace, 2, 1, {})
      feed("v2jJ")
      assert_equal(current_lines(), { "join 界  é", "tail" }, "J should insert one separator through the blank row")
      assert_equal(selection_texts(), { "join 界  " }, "the selection ending after the trimmed indent should include the separator")
      assert_equal(vim.api.nvim_buf_get_extmark_by_id(0, namespace, mark, {}), { 0, #"join 界  " },
        "the native extmark should stay on the untrimmed text")

      reset_case({ "AX", "  β" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("AX|^[ ]+")
      feed("vJ")
      assert_equal(selection_texts(), { "AX", "β" }, "a fully trimmed selection should select the grapheme at its mapped location")
    end,
  },
  {
    name = "blank-line insertion on a zero-byte file survives undo and redo",
    run = function()
      local path = vim.fn.tempname()
      vim.fn.writefile({}, path)
      vim.cmd.edit({ args = { path }, bang = true })
      assert_equal(position.has_final_newline(0), false, "the fixture should start with zero bytes")

      feed("2]<Space>")
      assert_equal(current_lines(), { "", "" }, "an empty buffer should get exactly two blank lines")
      assert_equal(position.has_final_newline(0), true, "the second line should end in a newline")
      assert_equal(helix.current_selection():primary().head.row, 3, "the original point should follow both newlines")
      feed("u")
      assert_equal(position.has_final_newline(0), false, "undo should restore a zero-byte buffer")
      feed("U")
      assert_equal(current_lines(), { "", "" }, "redo should restore both blank lines")
      assert_equal(position.has_final_newline(0), true, "redo should restore the final newline")
      vim.cmd.enew({ bang = true })
      vim.fn.delete(path)
    end,
  },
  {
    name = "blank lines below a directed selection stay outside it",
    run = function()
      reset_case({ "first", "é" }, 1, 0)
      vim.bo.endofline = true
      feed("v%<M-;>2]<Space>")
      assert_equal(current_lines(), { "first", "é", "", "" }, "two blank lines should be appended")
      assert_equal(selection_texts(), { "first\né\n" }, "the old final newline should be the selection's last grapheme")
      assert_equal(helix.current_selection():primary():direction(), -1, "the selection should stay backward")
      assert_equal(vim.g.helix_mode_label, "SELECT", "blank-line insertion should keep Select mode active")
    end,
  },
  {
    name = "syntax selections expand and shrink",
    run = function()
      reset_case({ "return foo(bar)" }, 1, 11)
      start_treesitter("lua")
      helix.expand_selection()
      local first = selection_texts()
      helix.expand_selection()
      local expanded = selection_texts()
      assert_equal(#first > 0 and #expanded > 0, true, "alt-o should select syntax nodes")
      helix.shrink_selection()
      assert_equal(selection_texts(), first, "alt-i should restore the previous syntax selection")
    end,
  },
  {
    name = "syntax expansion starts in an injection and can reach the host fence",
    run = function()
      reset_case({ "Intro", "```toml", "[editor.cursor-shape]", 'insert = "bar"', "```", "After" }, 3, 1)
      start_treesitter("markdown")
      helix.expand_selection()
      assert_equal(selection_texts(), { "editor" }, "the first expansion should select the TOML key")
      helix.expand_selection()
      assert_equal(selection_texts(), { "editor.cursor-shape" }, "the second expansion should select the dotted key")

      local fence = "```toml\n[editor.cursor-shape]\ninsert = \"bar\"\n```\n"
      for _ = 1, 5 do
        if selection_texts()[1] == fence then
          break
        end
        helix.expand_selection()
      end
      assert_equal(selection_texts(), { fence }, "repeated expansion should reach the Markdown fence")
      helix.shrink_selection()
      assert_equal(selection_texts(), { '[editor.cursor-shape]\ninsert = "bar"\n' },
        "shrinking from the fence should restore the injected selection")
    end,
  },
  {
    name = "textobjects use the tree for the active fence when a language has several injections",
    run = function()
      local lines = {
        "Intro", "```lua", "-- lead", "local function first()", "  return 'alpha'", "end", "```",
        "Spacer", "```lua", "-- lead", "local function second()", "  return 'beta'", "end", "```", "Outro",
      }
      local second = "local function second()\n  return 'beta'\nend"
      reset_case(lines, 10, 0)
      start_treesitter("markdown")
      assert(vim.treesitter.get_parser(0)):parse(true)
      feed("]f")
      assert_equal(selection_texts(), { second }, "]f should navigate inside the second Lua fence")

      reset_case(lines, 12, 3)
      start_treesitter("markdown")
      assert(vim.treesitter.get_parser(0)):parse(true)
      feed("maf")
      assert_equal(selection_texts(), { second }, "maf should use the Lua tree containing the cursor")

      helix.keep_primary_selection_or_cursor()
      vim.api.nvim_buf_set_lines(0, 10, 11, false, { "local function renamed()" })
      vim.api.nvim_win_set_cursor(0, { 10, 0 })
      feed("]f")
      assert_equal(selection_texts(), { "local function renamed()\n  return 'beta'\nend" }, "a later command should read the edited tree")
    end,
  },
  {
    name = "line bounds and syntax siblings preserve a backward single cell",
    run = function()
      reset_case({ "ab c", "tail" }, 1, 2)
      helix.flip_selection_direction()
      helix.extend_to_line_bounds()
      assert_equal(selection_texts(), { "ab c\n" }, "X should select the whole line")
      assert_equal(helix.primary_range():direction(), -1, "X should preserve the backward direction")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 0 }, "the backward line should land at its start")

      reset_case({ "return foo(bar, baz)" }, 1, 11)
      start_treesitter("lua")
      helix.flip_selection_direction()
      helix.select_all_treesitter_siblings()
      assert_equal(selection_texts(), { "bar", "baz" }, "alt-a should select both arguments")
      for _, range in ipairs(helix.current_selection().ranges) do
        assert_equal(range:direction(), -1, "siblings should inherit the backward direction")
      end
    end,
  },
  {
    name = "syntax children are named and sibling traversal includes punctuation",
    run = function()
      reset_case({ "return foo(bar, baz)" }, 1, 11)
      start_treesitter("lua")
      helix.select_all_treesitter_siblings()
      assert_equal(selection_texts(), { "bar", "baz" }, "alt-a should select all named siblings")

      reset_case({ "return foo(bar, baz)" }, 1, 11)
      start_treesitter("lua")
      helix.select_treesitter_sibling("forward")
      assert_equal(selection_texts(), { "," }, "alt-n should select the next syntax token")
      helix.select_treesitter_sibling("forward")
      assert_equal(selection_texts(), { "baz" }, "alt-n should continue to the next argument")
      helix.select_treesitter_sibling("backward")
      assert_equal(selection_texts(), { "," }, "alt-p should select the preceding syntax token")
      helix.select_all_treesitter_children()
      assert_equal(selection_texts(), { "," }, "alt-I on the comma should stay on the leaf token")
      helix.select_all_treesitter_siblings()
      assert_equal(selection_texts(), { "bar", "baz" }, "alt-a on the comma should select the named arguments")

      reset_case({ "return foo(bar, baz)" }, 1, 7)
      start_treesitter("lua")
      helix.expand_selection()
      while selection_texts()[1] ~= "foo(bar, baz)" do
        local before = selection_texts()
        helix.expand_selection()
        if vim.deep_equal(selection_texts(), before) then
          break
        end
      end
      helix.select_all_treesitter_children()
      assert_equal(selection_texts(), { "foo", "(bar, baz)" }, "alt-I should select all named children")

      reset_case({ "return foo(bar, baz)" }, 1, 11)
      start_treesitter("lua")
      helix.move_parent_node_boundary("end")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 14 }, "alt-e should move just past the current syntax node")
      helix.move_parent_node_boundary("start")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 10 }, "alt-b should move to the current syntax node start")
      helix.move_parent_node_boundary("start")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 7 }, "repeated alt-b should climb to an earlier parent start")
    end,
  },
  {
    name = "shrink stays inside the selection and boundaries use the whole selection",
    run = function()
      reset_case({ 'notes = r"""payload"""' }, 1, 8)
      start_treesitter("python")
      helix.shrink_selection()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 8 }, "alt-i at a cursor should stay on that cell")

      reset_case({ "return foo(alpha + beta * gamma)" }, 1, 11)
      start_treesitter("lua")
      helix.toggle_select_mode()
      feed("9l")
      local part = selection_texts()
      helix.shrink_selection()
      assert_equal(selection_texts(), { "alpha" }, "alt-i should shrink to a child wholly inside the selection")
      assert_equal(part, { "alpha + be" }, "the original selection should straddle two children")

      reset_case({ "return foo(alpha + beta * gamma)" }, 1, 11)
      start_treesitter("lua")
      helix.toggle_select_mode()
      feed("9l")
      helix.move_parent_node_boundary("end")
      assert_equal(selection_texts(), { "alpha + beta * gamma)" },
        "alt-e should use the enclosing syntax node for the whole selection")
    end,
  },
  {
    name = "new normal-mode Helix aliases are installed",
    run = function()
      local expected = {
        ["<Left>"] = "Left",
        ["<Home>"] = "Goto line start",
        ["<PageDown>"] = "Page down",
        ["<C-j>"] = "jjui",
        ["gk"] = "Show docs for item under cursor in a buffer",
        ["`"] = "Lowercase selections",
        ["<A-`>"] = "Uppercase selections",
        ["X"] = "Extend selections to line bounds",
        ["<A-x>"] = "Shrink selections to line bounds",
        ["S"] = "Split selections by regex",
        ["<A-->"] = "Merge overlapping selections",
        ["<A-_>"] = "Merge consecutive selections",
        ["<A-,>"] = "Remove primary selection",
        ["J"] = "Join selected lines",
        ["<A-J>"] = "Join selected lines and select spaces",
        ["<A-o>"] = "Expand syntax selection",
        ["<A-i>"] = "Shrink syntax selection",
        ["<A-I>"] = "Select all syntax children",
        ["<A-a>"] = "Select all syntax siblings",
        ["<A-u>"] = "Earlier history",
        ["<A-U>"] = "Later history",
        ["<C-w><C-w>"] = "Goto next window",
        ["<C-w><C-s>"] = "Horizontal bottom split",
        ["<C-w><C-v>"] = "Vertical right split",
        ["<C-w><Left>"] = "Jump to left split",
      }
      for lhs, description in pairs(expected) do
        local mapping = vim.fn.maparg(lhs, "n", false, true)
        assert_equal(mapping.desc, description, lhs .. " should use the Helix-compatible mapping")
      end
      assert_equal(vim.fn.maparg("<C-k>", "n"), "", "control-k should remain unbound in normal mode")
      assert_equal(vim.fn.maparg("<C-g>", "n"), "", "control-g should retain its native Neovim behavior")
    end,
  },
  {
    name = "j updates single preview instead of sticking",
    run = function()
      reset_case({ "one", "two", "three" }, 1, 0)
      leave_single_preview_active()
      helix.normal_motion("j")()
      helix.normal_motion("j")()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 3, 0 }, "j should keep advancing from the current row")
    end,
  },
  {
    name = "plain j uses visual lines while gj uses textual lines",
    run = function()
      reset_case({ string.rep("a", 200), "second" }, 1, 0)
      vim.wo.wrap = true
      helix.move_visual_line_down()
      assert_equal(vim.api.nvim_win_get_cursor(0)[1], 1, "j should remain on the same text row when moving over a wrap")

      vim.api.nvim_win_set_cursor(0, { 1, 0 })
      helix.move_textual_line_down()
      assert_equal(vim.api.nvim_win_get_cursor(0)[1], 2, "gj should move to the next actual text row")
      vim.wo.wrap = false
    end,
  },
  {
    name = "visual motion keeps its goal on short lines and collapse resets it",
    run = function()
      for _, wrap in ipairs({ false, true }) do
        reset_case({ "abcdefghijklmnop", "abcdefghijklmnop", "x", "abcdefghijklmnop" }, 2, 12)
        vim.wo.wrap = wrap
        feed("vj2k")
        assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 12 },
          "select-mode vertical motion should return to the original column after crossing the short line")

        reset_case({ "}", "", "abcdefghijk", "abcdefghijklmnop", "pub foo" }, 5, 0)
        vim.wo.wrap = wrap
        feed("h2k;k")
        assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 0 },
          "collapse should use the current display column for the next vertical move")
      end
      vim.wo.wrap = false
    end,
  },
  {
    name = "unicode h and l move by symbol not utf8 byte",
    run = function()
      reset_case({ "∀βx" }, 1, 0)

      helix.normal_motion("l")()
      assert_equal(state_module.current_pos_1indexed(), { 1, 2 }, "first l should move across the whole ∀ symbol")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 3 }, "real cursor should land on the next symbol byte offset")

      helix.normal_motion("l")()
      assert_equal(state_module.current_pos_1indexed(), { 1, 3 }, "second l should move across the whole β symbol")

      helix.normal_motion("h")()
      assert_equal(state_module.current_pos_1indexed(), { 1, 2 }, "h should move back across the whole β symbol")
    end,
  },
  {
    name = "delete removes whole unicode symbol",
    run = function()
      reset_case({ "∀x" }, 1, 0)

      helix.delete()

      assert_equal(current_lines(), { "x" }, "delete should remove the full ∀ symbol instead of corrupting its bytes")
      assert_equal(state_module.current_pos_1indexed(), { 1, 1 }, "cursor should remain at the start of the surviving text")
    end,
  },
  {
    name = "delete unicode subscript keeps cursor at surviving token edge",
    run = function()
      reset_case({ "axiom OperationPtr.dominates (op₁ op₂ : OperationPtr) (ctx : WfIRContext OpInfo) : Prop" }, 1, 0)
      state_module.move_cursor_to_pos({ 1, 37 })
      helix.toggle_select_mode()
      helix.delete()

      assert_equal(current_lines(), { "axiom OperationPtr.dominates (op₁ op : OperationPtr) (ctx : WfIRContext OpInfo) : Prop" }, "deleting the unicode subscript should only remove that symbol")
      assert_equal(state_module.current_pos_1indexed(), { 1, 37 }, "cursor should stay right after the surviving 'op' token after deleting the unicode subscript")
    end,
  },
  {
    name = "inserting before unicode selection exits at true insertion endpoint",
    run = function()
      reset_case({ "(∀x)" }, 1, 1)
      feed("mim")
      helix.insert_mode()
      vim.wait(50)

      local row, col0 = unpack(vim.api.nvim_win_get_cursor(0))
      vim.api.nvim_buf_set_text(0, row - 1, col0, row - 1, col0, { "hello" })
      finish_headless_insert()
      vim.wait(100)

      assert_equal(current_lines(), { "(hello∀x)" }, "inserting before a unicode selection should preserve the selected text")
      assert_equal(state_module.current_pos_1indexed(), { 1, 7 }, "cursor should stay at the end of the inserted text after leaving insert mode")
    end,
  },
  {
    name = "insert_mode uses updated row after vertical motion",
    run = function()
      reset_case({ "one", "two", "three" }, 1, 0)
      leave_single_preview_active()
      helix.normal_motion("j")()
      helix.normal_motion("j")()
      helix.insert_mode()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 3, 0 }, "insert should start on the moved row")
      finish_headless_insert()
    end,
  },
  {
    name = "cursor-only insert does not reuse an invisible preview after moving a visual line",
    run = function()
      reset_case({ "one", "two", "three" }, 2, 0)
      leave_single_preview_active()

      helix.insert_mode()
      simulate_headless_insert("x")
      helix.move_visual_line_up()

      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 1 }, "k after a cursor-only insert should move from the retained insertion endpoint")
      helix.insert_mode()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 1 }, "the next insert should start at the moved cursor, not the previous row")
      simulate_headless_insert("y")

      assert_equal(current_lines(), { "oyne", "xtwo", "three" }, "both inserts should edit their respective cursor rows and columns")
      helix.undo()
      assert_equal(current_lines(), { "one", "xtwo", "three" }, "one undo should remove only the second insert")
      helix.undo()
      assert_equal(current_lines(), { "one", "two", "three" }, "a second undo should remove the first insert")
    end,
  },
  {
    name = "word motion after newline insert uses the cursor moved to the next line",
    run = function()
      reset_case({ "abc", "def ghi" }, 1, 3)

      helix.insert_mode()
      finish_headless_insert()
      vim.wait(100)
      helix.move_visual_line_down()

      assert_equal(vim.api.nvim_win_get_cursor(0), { 2, 3 }, "j should move the real cursor down from the newline cell")
      assert_equal(helix.primary_range():cursor(), { 2, 4 }, "j should replace the invisible post-insert newline entry")

      helix.apply_word_motion("prev_word_start", 1)
      assert_equal(helix.primary_range():cursor(), { 2, 1 }, "b should start from the moved cursor rather than the old newline cell")
    end,
  },
  {
    name = "visual line motion after selection insert uses the insertion endpoint column",
    run = function()
      reset_case({ "abcdefghijklmnop", "0123456789", "ABCDEFGHIJKLMNOP" }, 2, 2)
      helix.toggle_select_mode()
      for _ = 1, 4 do
        helix.normal_motion("l")()
      end
      helix.insert_mode()
      vim.wait(50)
      vim.api.nvim_buf_set_text(0, 1, 2, 1, 2, { "XX" })
      vim.api.nvim_exec_autocmds("TextChangedI", { buffer = 0 })
      finish_headless_insert()
      vim.wait(100)

      assert_equal(selection_texts(), { "23456" }, "insert should preserve the selected text")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 2, 4 }, "insert should leave the real cursor at the selection start")
      local retained = helix.primary_range()
      assert_equal(retained:anchor_cell(), { 2, 9 }, "the retained selection anchor should become its opposite end")
      assert_equal(retained:cursor(), { 2, 5 }, "the retained selection cursor should match the insertion endpoint")

      helix.move_visual_line_up()

      assert_equal(selection_texts(), {}, "k after inserting before a selection should retire the old highlight")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 4 }, "k should retain the insertion endpoint column")
      helix.insert_mode()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 4 }, "the next insert should use the cursor reached after the selection")
      finish_headless_insert()
    end,
  },
  {
    name = "backspace in multi-insert deletes at every cursor",
    run = function()
      reset_case({ "abc", "abc" }, 1, 3)
      helix.copy_selection_on_adjacent_line(1)
      feed("i<BS><Esc>")

      assert_equal(current_lines(), { "ab", "ab" }, "backspace in multi-insert should delete before every active cursor")
      assert_equal(all_cursor_positions(), { { 1, 3 }, { 2, 3 } }, "escaping multi-insert backspace should keep both cursors aligned")
    end,
  },
  {
    name = "backspace in multi-insert keeps cursors before suffix after unicode",
    run = function()
      reset_case({ "∀ab", "∀ab" }, 1, 4)
      helix.copy_selection_on_adjacent_line(1)
      feed("i<BS><Esc>")

      assert_equal(current_lines(), { "∀b", "∀b" }, "backspace should delete the character before every cursor")
      assert_equal(all_cursor_positions(), { { 1, 4 }, { 2, 4 } }, "backspace after a multibyte symbol should leave every cursor before the suffix")
      assert_equal(helix.primary_range():cursor(), { 2, 2 }, "backspace after a multibyte symbol should preserve the logical insertion endpoint")
    end,
  },
  {
    name = "queued multi-insert keys apply backspace before later text",
    run = function()
      reset_case({ "é AX1 AX22", "👩‍💻 AX333" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("AX[0-9]+")
      helix.flip_selection_direction()
      helix.rotate_selections("forward")
      feed("i界x<BS>é<esc>")
      assert_equal(current_lines(), { "é 界éAX1 界éAX22", "👩‍💻 界éAX333" }, "backspace should remove x before the final insert at every cursor")
    end,
  },
  {
    name = "normal mode backspace is unmapped to a no-op",
    run = function()
      local backspace_map = vim.fn.maparg("<BS>", "n", false, true)
      assert_equal(backspace_map.rhs, "<Nop>", "normal mode backspace should be explicitly disabled")
    end,
  },
  {
    name = "I and A use Helix line boundaries",
    run = function()
      reset_case({ "  alpha  " }, 1, 5)
      helix.insert_at_line_start()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 2 }, "I should insert before the first non-whitespace character")
      finish_headless_insert()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 2 }, "escaping I should retain its insertion endpoint")
      assert_equal(helix.primary_range():cursor(), { 1, 3 }, "I should retain the same logical endpoint")

      reset_case({ "  alpha  " }, 1, 2)
      helix.insert_at_line_end()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 9 }, "A should insert after trailing whitespace")
      finish_headless_insert()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 9 }, "escaping A should retain its insertion endpoint")
      assert_equal(helix.primary_range():cursor(), { 1, 10 }, "A should retain the same logical endpoint")

      reset_case({ "    " }, 1, 2)
      helix.insert_at_line_start()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 0 }, "I should treat a whitespace-only line as nonempty")
      finish_headless_insert()

      reset_case({ "    " }, 1, 0)
      helix.insert_at_line_end()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 4 }, "A should remain at the end of a whitespace-only line")
      finish_headless_insert()
    end,
  },
  {
    name = "I and A use the active selection line and collapse the selection",
    run = function()
      reset_case({ "  alpha", "    beta" }, 1, 2)
      helix.toggle_select_mode()
      helix.move_textual_line_down()
      helix.insert_at_line_start()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 2, 4 }, "I should use the active end's line")
      assert_equal(selection_texts(), {}, "I should collapse the old selection")
      finish_headless_insert()

      reset_case({ "  alpha", "    beta" }, 2, 4)
      helix.toggle_select_mode()
      helix.move_visual_line_up()
      helix.insert_at_line_end()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 7 }, "A should use the active end's line")
      assert_equal(selection_texts(), {}, "A should collapse the old selection")
      finish_headless_insert()
    end,
  },
  {
    name = "change selection retains its insertion endpoint and undo state",
    run = function()
      reset_case({ "abcd" }, 1, 1)
      helix.toggle_select_mode()
      helix.normal_motion("l")()
      helix.change_selection("_")
      vim.api.nvim_buf_set_text(0, 0, 1, 0, 1, { "X" })
      vim.api.nvim_exec_autocmds("TextChangedI", { buffer = 0 })
      finish_headless_insert()
      vim.wait(100)

      assert_equal(current_lines(), { "aXd" }, "change should replace the selected cells")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 2 }, "escaping change should stay at the insertion endpoint")
      assert_equal(helix.primary_range():cursor(), { 1, 3 }, "change should retain the logical insertion endpoint")
      assert_primary_cursor_synced("change escape")

      helix.undo()
      assert_equal(current_lines(), { "abcd" }, "one undo should restore the changed selection")
      assert_primary_cursor_synced("change undo")
      helix.redo()
      assert_equal(current_lines(), { "aXd" }, "redo should restore the completed change")
      assert_primary_cursor_synced("change redo")
    end,
  },
  {
    name = "insert and append preserve their distinct escape endpoints",
    run = function()
      reset_case({ "abcdef" }, 1, 2)
      helix.insert_mode()
      finish_headless_insert()
      assert_equal(state_module.current_pos_1indexed(), { 1, 3 }, "escaping i without edits should keep its insertion point")
      assert_primary_cursor_synced("insert escape")

      reset_case({ "abcdef" }, 1, 2)
      helix.insert_mode()
      simulate_headless_insert("X")
      assert_equal(current_lines(), { "abXcdef" }, "i should insert before the cursor cell")
      assert_equal(state_module.current_pos_1indexed(), { 1, 4 }, "escaping i after typing should keep the insertion endpoint instead of retreating")
      assert_primary_cursor_synced("edited insert escape")

      reset_case({ "abcdef" }, 1, 2)
      helix.append_mode()
      assert_equal(state_module.current_pos_1indexed(), { 1, 4 }, "a should initially move after the cursor cell")
      finish_headless_insert()
      assert_equal(state_module.current_pos_1indexed(), { 1, 3 }, "escaping a without edits should restore the original cursor cell")
      assert_primary_cursor_synced("append escape")
    end,
  },
  {
    name = "multicursor insert endpoints remain synchronized through vertical motion",
    run = function()
      reset_case({ "  one", "  two", "  three", "  four" }, 1, 4)
      helix.copy_selection_on_adjacent_line(1)
      helix.insert_at_line_start()
      finish_headless_insert()

      assert_equal(all_cursor_positions(), { { 1, 3 }, { 2, 3 } }, "I should retain every tracked insertion endpoint")
      helix.move_textual_line_down()
      assert_equal(all_cursor_positions(), { { 2, 3 }, { 3, 3 } }, "j should update every retained insertion endpoint")
      assert_primary_cursor_synced("multicursor vertical motion")
    end,
  },
  {
    name = "motion families replace a retained single-cursor insert endpoint",
    run = function()
      local motion_cases = {
        {
          name = "horizontal",
          expected = { 2, 4 },
          apply = function()
            helix.normal_motion("l")()
          end,
        },
        {
          name = "textual vertical",
          expected = { 3, 3 },
          apply = helix.move_textual_line_down,
        },
        {
          name = "visual vertical",
          expected = { 3, 3 },
          apply = helix.move_visual_line_down,
        },
        {
          name = "line end",
          expected = { 2, 12 },
          apply = helix.goto_line_end,
        },
        {
          name = "line start",
          expected = { 2, 1 },
          apply = helix.goto_line_start,
        },
        {
          name = "file start",
          expected = { 1, 1 },
          apply = helix.goto_file_start,
        },
        {
          name = "last line",
          expected = { 4, 1 },
          apply = helix.goto_last_line,
        },
        {
          name = "scroll",
          expected = { 3, 3 },
          apply = function()
            helix.scroll_half_page(1, 1)
          end,
        },
        {
          name = "word",
          expected = { 2, 8 },
          apply = function()
            helix.apply_word_motion("next_word_start", 1)
          end,
        },
        {
          name = "find character",
          expected = { 2, 9 },
          apply = function()
            with_stubbed_getcharstr("b", function()
              helix.find_char_motion("f")()
            end)
          end,
        },
      }

      for _, motion_case in ipairs(motion_cases) do
        reset_case({ "zero", "  alpha beta", "0123456789", "last" }, 2, 6)
        helix.insert_at_line_start()
        finish_headless_insert()
        assert_primary_cursor_synced(motion_case.name .. " setup")

        motion_case.apply()

        assert_equal(state_module.current_pos_1indexed(), motion_case.expected, motion_case.name .. " should move from the retained insertion endpoint")
        assert_primary_cursor_synced(motion_case.name)
      end
    end,
  },
  {
    name = "I and A autoindent a truly empty line in the same undo step",
    run = function()
      for _, command in ipairs({ helix.insert_at_line_start, helix.insert_at_line_end }) do
        reset_case({ "fn main() {", "", "}" }, 2, 0)
        vim.bo.filetype = "rust"
        command()

        assert_equal(current_lines(), { "fn main() {", "    ", "}" }, "an empty Rust line should gain its computed indent")
        assert_equal(vim.api.nvim_win_get_cursor(0), { 2, 4 }, "insert should begin after the computed indent")

        vim.api.nvim_buf_set_text(0, 1, 4, 1, 4, { "x" })
        finish_headless_insert()
        vim.wait(100)
        assert_equal(current_lines(), { "fn main() {", "    x", "}" }, "typed text should follow the computed indent")

        helix.undo()
        assert_equal(current_lines(), { "fn main() {", "", "}" }, "one undo should remove both the indent and inserted text")
        assert_equal(helix.primary_range():cursor(), { 2, 1 }, "undo should not retain a logical cursor beyond the restored empty line")
      end
    end,
  },
  {
    name = "line-boundary insert autoindents every cursor",
    run = function()
      reset_case({ "fn main() {", "", "", "}" }, 2, 0)
      vim.bo.filetype = "rust"
      helix.copy_selection_on_adjacent_line(1)
      helix.insert_at_line_start()

      assert_equal(current_lines(), { "fn main() {", "    ", "    ", "}" }, "each empty cursor line should be autoindented")
      assert_equal(all_cursor_positions(), { { 2, 5 }, { 3, 5 } }, "each insert cursor should sit after its computed indent")
      finish_headless_insert()
    end,
  },
  {
    name = "empty-line insertion encodes indent using variable tab stops",
    run = function()
      reset_case({ "main", "", "tail" }, 2, 0)
      vim.bo.tabstop = 4
      vim.bo.vartabstop = "3,6"
      vim.bo.expandtab = false
      vim.bo.indentexpr = "9"
      helix.insert_at_line_start()
      assert_equal(current_lines(), { "main", "\t\t", "tail" }, "the indent should cover exactly nine display cells")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 2, 2 }, "Insert mode should start after the variable-width tabs")
      finish_headless_insert()
    end,
  },
  {
    name = "open line below keeps its cursor on the inserted text",
    run = function()
      reset_case({ "abc" }, 1, 3)
      feed("oxyz<Esc>")
      assert_equal(current_lines(), { "abc", "xyz" }, "o should insert the text on the new line")
      assert_equal(state_module.current_pos_1indexed(), { 2, 3 }, "escaping o should keep the cursor at the insertion endpoint")
    end,
  },
  {
    name = "open line above keeps its cursor on the inserted text",
    run = function()
      reset_case({ "abc" }, 1, 3)
      feed("Oup<Esc>")
      assert_equal(current_lines(), { "up", "abc" }, "O should insert the text on the new line")
      assert_equal(state_module.current_pos_1indexed(), { 1, 2 }, "escaping O should leave the cursor on the last inserted character")
    end,
  },
  {
    name = "copy_selection_on_adjacent_line skips short line for same-column clone",
    run = function()
      reset_case({ "12345", "1", "12345" }, 1, 4)
      helix.copy_selection_on_adjacent_line(1)
      assert_equal(all_cursor_positions(), { { 1, 5 }, { 3, 5 } }, "first C should skip the short line and clone to the nearest same-column line")
    end,
  },
  {
    name = "copy_selection_on_adjacent_line from skipped clone continues searching",
    run = function()
      reset_case({ "12345", "1", "12345", "12345" }, 1, 4)
      helix.copy_selection_on_adjacent_line(1)
      helix.copy_selection_on_adjacent_line(1)
      assert_equal(all_cursor_positions(), { { 1, 5 }, { 3, 5 }, { 4, 5 } }, "second C should keep searching for the next same-column line")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 4, 4 }, "the newest same-column clone should become the primary cursor")
    end,
  },
  {
    name = "copy_selection_on_adjacent_line upward makes upper clone primary",
    run = function()
      reset_case({ "11111", "22222", "33333" }, 2, 4)
      helix.copy_selection_on_adjacent_line(-1)
      assert_equal(all_cursor_positions(), { { 1, 5 }, { 2, 5 } }, "alt-C should create a cursor above while keeping the original selection")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 4 }, "the new upper clone should become the primary cursor")
    end,
  },
  {
    name = "copy_selection_on_adjacent_line respects counts in both directions",
    run = function()
      reset_case({ "11111", "22222", "33333", "44444", "55555" }, 2, 4)
      helix.copy_selection_on_adjacent_line(1, 2)
      assert_equal(all_cursor_positions(), { { 2, 5 }, { 3, 5 }, { 4, 5 } }, "2C should create two new clones below")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 4, 4 }, "counted C should make the newest lower clone primary")

      reset_case({ "11111", "22222", "33333", "44444", "55555" }, 4, 4)
      helix.copy_selection_on_adjacent_line(-1, 2)
      assert_equal(all_cursor_positions(), { { 2, 5 }, { 3, 5 }, { 4, 5 } }, "2 alt-C should create two new clones above")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 2, 4 }, "counted alt-C should make the newest upper clone primary")
    end,
  },
  {
    name = "vertical cloning skips displayed cells inside tabs and wide characters",
    run = function()
      reset_case({ " a", "\ta", "界a", " é" }, 1, 1)
      vim.bo.tabstop = 4
      helix.copy_selection_on_adjacent_line(1)
      assert_equal(all_cursor_positions(), { { 1, 2 }, { 4, 2 } }, "C should land only on an exact display column")
    end,
  },
  {
    name = "vertical cloning can continue when the primary has reached EOF",
    run = function()
      reset_case({ "TAG1", "word", "TAG2" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("TAG[12]")
      helix.rotate_selections("forward")
      assert_equal(helix.current_selection():primary():cursor()[1], 3, "the primary should start on the last row")
      helix.copy_selection_on_adjacent_line(1, 2)
      assert_equal(selection_texts(), { "TAG1", "word", "TAG2" }, "the other selection should clone")
      assert_equal(helix.current_selection().primary_index, 3, "the primary should stay on the last row")
    end,
  },
  {
    name = "vertical cloning resets the desired column when no row can be copied",
    run = function()
      reset_case({ "\t  TAG", "界", "\t  NEXT" }, 1, 3)
      vim.bo.tabstop = 4
      feed("jCj")
      assert_equal(all_cursor_positions(), { { 3, 1 } }, "the next j should follow the actual column of the short row")
    end,
  },
  {
    name = "splitting newline-only selections keeps newline cells and chooses the first piece",
    run = function()
      reset_case({ "alpha", "", "beta" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches([[\n]])
      helix.rotate_selections("forward")
      assert_equal(helix.current_selection().primary_index, 2, "the last newline should be primary")
      helix.split_selection_by_line()
      assert_equal(helix.current_selection():texts(), { "\n", "\n" }, "<A-s> should keep the newline-only pieces")
      assert_equal(helix.current_selection().primary_index, 1, "<A-s> should choose the first split piece")
    end,
  },
  {
    name = "regex selection stays inside the selected theorem parameters",
    run = function()
      local line = "theorem allTrue_cons_of_neg {α : Type} (test : α → Bool) (a : α) (as : List α) (h : test a = false) : allTrue test (a :: as) = allTrue test as := by rfl"
      local first = line:find("(test :", 1, true)
      local last = line:find(") (h", 1, true)
      local expected = {
        { 1, first },
        { 1, (line:find("(a :", 1, true)) },
        { 1, (line:find("(as :", 1, true)) },
      }
      for _, backward in ipairs({ false, true }) do
        reset_case({ line }, 1, (backward and last or first) - 1)
        helix.toggle_select_mode()
        local distance = position.grapheme_count(line:sub(first, last)) - 1
        for _ = 1, distance do
          helix.normal_motion(backward and "h" or "l")()
        end
        assert_equal(helix.primary_range():text(), line:sub(first, last), "the initial selection should cover only the requested parameters")
        with_stubbed_input("\\(", helix.select_regex_matches)
        assert_equal(all_cursor_positions(), expected, "s should select only the three opening parentheses inside the parameters")
        assert_equal(helix.current_selection():texts(), { "(", "(", "(" }, "each regex range should contain one opening parenthesis")
        assert_primary_cursor_synced("parameter regex selection")
      end
    end,
  },
  {
    name = "regex selection clips Unicode and multiline edges",
    run = function()
      for _, lines in ipairs({ { "α é(x) (outside)" }, { "α é(x)", "(y) (outside)" } }) do
        reset_case(lines, 1, #"α ")
        helix.toggle_select_mode()
        for _ = 1, 3 do
          helix.normal_motion("l")()
        end
        if #lines > 1 then
          helix.normal_motion("j")()
          for _ = 1, 3 do
            helix.normal_motion("h")()
          end
        end
        helix.select_regex_matches("\\(")
        local expected = { { 1, #"α é" + 1 } }
        if #lines > 1 then
          expected[#expected + 1] = { 2, 1 }
        end
        assert_equal(all_cursor_positions(), expected, "regex matches should respect grapheme columns and both selection edges")
      end
    end,
  },
  {
    name = "whole-buffer regex selection includes the last line and final newline",
    run = function()
      reset_case({ "é AX1", "👩‍💻 AX22" }, 1, 0)
      vim.bo.endofline = true
      helix.select_whole_buffer()
      helix.select_regex_matches("AX[0-9]+")
      assert_equal(selection_texts(), { "AX1", "AX22" }, "regex selection should reach the last physical line")

      helix.select_whole_buffer()
      helix.select_regex_matches("\\n")
      assert_equal(selection_texts(), { "\n", "\n" }, "regex selection should include the terminal LF")
    end,
  },
  {
    name = "regex split and filter respect partial line selections",
    run = function()
      for _, operation in ipairs({ "split", "keep", "remove" }) do
        reset_case({ "prefix abc outside" }, 1, #"prefix ")
        helix.toggle_select_mode()
        helix.normal_motion("l")()
        helix.normal_motion("l")()
        if operation == "split" then
          helix.split_selection_by_regex("outside")
        else
          with_stubbed_input("outside", function()
            helix.filter_selections_by_regex(operation == "keep")
          end)
        end
        assert_equal(helix.current_selection():texts(), { "abc" }, "regex operations must not inspect text beyond the selected end")
      end
    end,
  },
  {
    name = "adjacent regex matches stay as separate cursors",
    run = function()
      reset_case({ "aaaaa" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("a")
      assert_equal(all_cursor_positions(), { { 1, 1 }, { 1, 2 }, { 1, 3 }, { 1, 4 }, { 1, 5 } }, "adjacent single-character matches should not merge into one cursor")
    end,
  },
  {
    name = "unicode regex match deletes whole symbol",
    run = function()
      reset_case({ "∀x" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("∀")
      helix.delete()
      assert_equal(current_lines(), { "x" }, "unicode regex selection should target only the matched symbol")
      assert_equal(state_module.current_pos_1indexed(), { 1, 1 }, "cursor should stay at the start of the remaining text after deleting a unicode regex match")
    end,
  },
  {
    name = "incremental search previews first match and restores on cancel",
    run = function()
      reset_case({ "alpha beta alpha gamma alpha" }, 1, 17)
      local original_cursor = vim.api.nvim_win_get_cursor(0)
      local preview_range = nil
      local group = vim.api.nvim_create_augroup("axelcool1234-test-search-preview", { clear = true })

      vim.api.nvim_create_autocmd("CmdlineChanged", {
        group = group,
        callback = function()
          if vim.fn.getcmdtype() == "/" and vim.fn.getcmdline() == "alpha" then
            preview_range = primary_selection_range()
          end
        end,
      })

      helix.search_regex()
      feed_deferred("alpha<Esc>", 20, 300)
      vim.api.nvim_del_augroup_by_id(group)

      assert_equal(preview_range, { start_row = 1, start_col = 24, end_row = 1, end_col = 28 }, "typing /alpha should preview the next forward match before confirming")

      assert_equal(vim.api.nvim_win_get_cursor(0), original_cursor, "cancelling an incremental search should restore the original cursor")
      assert_equal(primary_selection_range(), nil, "cancelling an incremental search should clear the temporary preview")
    end,
  },
  {
    name = "queued search keys complete before repeating or continuing a macro",
    run = function()
      local lines = { "one tag", "two tag", "three tag", "four tag" }
      reset_case(lines, 1, 0)
      feed('"rQ/tag<CR>ndQ3gg"rq')
      assert_equal(current_lines(), { "one tag", "two ", "three tag", "four " },
        "recording and replaying a search followed by nd should delete the next match")

      reset_case(lines, 1, 0)
      feed('"rQ/tag<Esc>lQ3gg"rq')
      assert_equal(current_lines(), lines, "cancelled search keys should leave the text alone")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 3, 1 }, "l should move from the restored cursor in the macro")
    end,
  },
  {
    name = "search includes matches adjacent to the selection on either side",
    run = function()
      reset_case({ "x∀ ∀" }, 1, 0)
      helix.search_regex()
      feed_deferred("∀<CR>", 20, 300)
      assert_equal(helix.primary_range():cursor(), { 1, 2 }, "forward search should select the adjacent match")

      reset_case({ "∀ ∀x" }, 1, 7)
      helix.search_regex_backward()
      feed_deferred("∀<CR>", 20, 300)
      assert_equal(helix.primary_range():cursor(), { 1, 3 }, "backward search should select the adjacent match")
    end,
  },
  {
    name = "search repeat consumes a count in either direction",
    run = function()
      reset_case({ "x tag tag tag tag" }, 1, 0)
      helix.search_regex()
      feed_deferred("tag<CR>", 20, 300)
      feed("2n")
      assert_equal(helix.primary_range():start_cell(), { 1, 11 }, "2n should select the third match")
      feed("2N")
      assert_equal(helix.primary_range():start_cell(), { 1, 3 }, "2N should return to the first match")
    end,
  },
  {
    name = "search selects multiline matches and newlines",
    run = function()
      reset_case({ "xtag", "界 next", "tag", "👩‍💻 tail", "tag", "∀ end" }, 1, 0)
      vim.v.errmsg = ""
      helix.search_regex()
      feed_deferred([[tag\n(界|👩‍💻|∀)|tag]] .. "<CR>", 20, 300)
      assert_equal(vim.v.errmsg, "", "confirmation must use the compiled pattern without also running the raw prompt")
      assert_equal(helix.primary_range():text(), "tag\n界", "the first native alternative can span two lines")
      feed("2n")
      assert_equal(helix.primary_range():text(), "tag\n∀", "counted search must advance across both lines")
      feed("N")
      assert_equal(helix.primary_range():text(), "tag\n👩‍💻", "backward search must recover the same extent")

      reset_case({ "xtag", "next" }, 1, 0)
      helix.search_regex()
      feed_deferred([[\n]] .. "<CR>", 20, 300)
      assert_equal(helix.primary_range():text(), "\n", "a match ending at column one includes the preceding newline")
    end,
  },
  {
    name = "search preserves empty and explicit regex endpoints",
    run = function()
      reset_case({ "xb" }, 1, 0)
      helix.search_regex()
      feed_deferred("a*|b<CR>", 20, 300)
      assert_equal(primary_selection_range(), nil, "an empty first alternative must not backtrack into a consuming match")

      reset_case({ "x tag tag" }, 1, 0)
      helix.search_regex()
      feed_deferred([[t\zsa\zeg]] .. "<CR>", 20, 300)
      assert_equal(helix.primary_range():text(), "a", "Vim's explicit match endpoints still select the reported text")
      feed("n")
      assert_equal(helix.primary_range():start_cell(), { 1, 8 }, "repeat must use the next reported start")
    end,
  },
  {
    name = "backward search starts backward but n and N keep fixed directions",
    run = function()
      reset_case({ "alpha beta alpha gamma alpha" }, 1, 17)

      helix.search_regex_backward()
      feed_deferred("alpha<CR>", 20, 300)

      assert_equal(primary_selection_range(), { start_row = 1, start_col = 12, end_row = 1, end_col = 16 }, "? should first select the previous match")

      helix.search_next("forward")
      assert_equal(primary_selection_range(), { start_row = 1, start_col = 24, end_row = 1, end_col = 28 }, "n should still move forward after a ? search")

      helix.search_next("backward")
      assert_equal(primary_selection_range(), { start_row = 1, start_col = 12, end_row = 1, end_col = 16 }, "N should still move backward after a ? search")
    end,
  },
  {
    name = "select regex writes to slash register and drives n",
    run = function()
      reset_case({ "alpha beta alpha gamma alpha" }, 1, 0)
      helix.select_regex_matches("alpha")

      assert_equal(all_cursor_positions(), { { 1, 5 }, { 1, 16 }, { 1, 28 } }, "select regex without an existing preview should search the whole buffer")

      local slash_entry = which_key_entry("/")
      assert(slash_entry ~= nil, "slash register should be listed in which-key registers")
      assert(slash_entry.desc:find("alpha", 1, true), "slash register preview should contain the last select regex pattern")
      assert(not slash_entry.desc:find("\\v", 1, true), "slash register preview should store the raw pattern, not the compiled Vim regex")

      helix.search_next("forward")
      assert_equal(primary_selection_range(), { start_row = 1, start_col = 12, end_row = 1, end_col = 16 }, "n should continue from the regex selected by s via the slash register")
    end,
  },
  {
    name = "explicit search register becomes active for n",
    run = function()
      reset_case({ "alpha beta alpha gamma alpha" }, 1, 0)
      helix.select_register("a")
      helix.select_regex_matches("alpha")

      local user_entry = which_key_entry("a")
      assert(user_entry ~= nil, "explicit search register should be listed after writing a search pattern")
      assert(user_entry.desc:find("alpha", 1, true), "explicit search register preview should contain the search pattern")
      assert(not user_entry.desc:find("\\v", 1, true), "explicit search register preview should store the raw pattern")

      helix.search_next("forward")
      assert_equal(primary_selection_range(), { start_row = 1, start_col = 12, end_row = 1, end_col = 16 }, "n should use the last active search register, not only slash")
    end,
  },
  {
    name = "star searches selections with word boundaries and drives n",
    run = function()
      reset_case({ "alpha beta alpha" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("alpha|beta")
      local seen = capture_echo(function()
        helix.search_selection_detect_word_boundaries()
      end)

      local slash_entry = which_key_entry("/")
      assert(slash_entry ~= nil, "slash register should exist after star search")
      assert(slash_entry.desc:find("<alpha>", 1, true), "star should add word boundaries around alpha")
      assert(slash_entry.desc:find("<beta>", 1, true), "star should add word boundaries around beta")
      assert_equal(seen[#seen], "register '/' set to '<alpha>|<beta>'", "star should echo which search register was updated")

      helix.search_next("forward")
      assert_equal(primary_selection_range(), { start_row = 1, start_col = 7, end_row = 1, end_col = 10 }, "n after star should jump to the next whole-word match from the ORed selections")
    end,
  },
  {
    name = "star adds boundaries to a Unicode word",
    run = function()
      reset_case({ "éclair prééclair éclair " }, 1, 0)
      helix.apply_word_motion("next_word_end")

      local seen = capture_echo(function()
        helix.search_selection_detect_word_boundaries()
      end)
      assert_equal(seen[#seen], "register '/' set to '<éclair>'", "star should detect a whole Unicode word")

      helix.search_next("forward")
      assert_equal(helix.primary_range():start_cell(), { 1, 18 }, "n should skip the match inside a larger word")
    end,
  },
  {
    name = "alt-star searches selections without word boundaries",
    run = function()
      reset_case({ "alphabeta" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("alpha|beta")
      helix.select_register("a")
      local seen = capture_echo(function()
        helix.search_selection()
      end)

      local slash_entry = which_key_entry("/")
      local user_entry = which_key_entry("a")
      assert(user_entry ~= nil, "explicit register should exist after alt-star search")
      assert(not user_entry.desc:find("<alpha>", 1, true), "alt-star should not add word boundaries around alpha")
      assert(not user_entry.desc:find("<beta>", 1, true), "alt-star should not add word boundaries around beta")
      assert_equal(seen[#seen], "register 'a' set to 'alpha|beta'", "alt-star should echo the explicitly selected search register")
    end,
  },
  {
    name = "gh goes to line start while gs goes to first non-blank",
    run = function()
      reset_case({ "   abc" }, 1, 5)
      helix.goto_line_start()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 0 }, "gh should go to column 1")

      reset_case({ "   abc" }, 1, 5)
      helix.goto_first_nonblank()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 3 }, "gs should go to the first non-blank")
    end,
  },
  {
    name = "gl goes to line end",
    run = function()
      reset_case({ "abc   " }, 1, 0)
      helix.goto_line_end()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 5 }, "gl should go to the line end cell")
    end,
  },
  {
    name = "l and h traverse newline cells between lines",
    run = function()
      reset_case({ "abc", "def" }, 1, 3)
      helix.normal_motion("l")()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 2, 0 }, "l from a newline cell should move to the next line start")

      helix.normal_motion("h")()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 3 }, "h from a line start should move back to the previous line newline cell")
    end,
  },
  {
    name = "l retains logical EOF after a terminal newline",
    run = function()
      reset_case({ "ab" }, 1, 0)
      vim.bo.endofline = true
      feed("9l")
      assert_equal(helix.primary_range():cursor(), { 2, 1 }, "l should stop after the terminal newline")
      assert(helix.primary_range():is_empty(), "there is no cell after the terminal newline")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 2 }, "the real cursor should project onto the physical row")

      feed("h")
      assert_equal(helix.primary_range():cursor(), { 1, 3 }, "the first h should return to the newline cell")
      assert_equal(helix.primary_range():text(), "\n", "the cursor range should contain the terminal newline")
      feed("h")
      assert_equal(helix.primary_range():text(), "b", "the second h should return to the final text cell")

      reset_case({ "ab" }, 1, 0)
      feed("9l")
      assert_equal(helix.primary_range():cursor(), { 1, 3 }, "an unterminated line ends on its physical row")
      assert(helix.primary_range():is_empty(), "the end of an unterminated file should be empty")
    end,
  },
  {
    name = "b from end-of-line cell stays on the current line word",
    run = function()
      reset_case({ "abc", "def ghi" }, 2, 7)
      helix.apply_word_motion("prev_word_start")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 2, 4 }, "b from the line-end cell should move to the previous word on the same line")
    end,
  },
  {
    name = "repeat last motion replays find-char motion",
    run = function()
      reset_case({ "abcaefca" }, 1, 0)
      local original_getcharstr = vim.fn.getcharstr
      vim.fn.getcharstr = function()
        return "c"
      end

      local ok, err = pcall(function()
        helix.find_char_motion("f")()
      end)
      vim.fn.getcharstr = original_getcharstr
      if not ok then
        error(err)
      end

      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 2 }, "f should jump to the next matching character")
      helix.repeat_last_motion()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 6 }, "alt-dot should repeat the last find-char motion")
    end,
  },
  {
    name = "repeat last motion preserves select mode for find-char motion",
    run = function()
      reset_case({ "abcaefca" }, 1, 0)
      helix.toggle_select_mode()
      local original_getcharstr = vim.fn.getcharstr
      vim.fn.getcharstr = function()
        return "c"
      end

      local ok, err = pcall(function()
        helix.find_char_motion("f")()
      end)
      vim.fn.getcharstr = original_getcharstr
      if not ok then
        error(err)
      end

      assert_equal(selection_texts(), { "abc" }, "f in select mode should extend the selection to the first matching character")
      helix.repeat_last_motion()
      assert_equal(selection_texts(), { "abcaefc" }, "alt-dot should repeat find-char while preserving select mode extension semantics")
      assert_equal(vim.g.helix_mode_label, "SELECT", "alt-dot should keep select mode active when repeating a select-mode find-char motion")
    end,
  },
  {
    name = "reverse repeat last motion replays find-char in the opposite direction",
    run = function()
      reset_case({ "acbcdeca" }, 1, 1)
      local original_getcharstr = vim.fn.getcharstr
      vim.fn.getcharstr = function()
        return "c"
      end

      local ok, err = pcall(function()
        helix.find_char_motion("f")()
      end)
      vim.fn.getcharstr = original_getcharstr
      if not ok then
        error(err)
      end

      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 3 }, "f should jump to the next matching character")
      helix.repeat_last_motion_reverse()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 1 }, "alt-shift-dot should replay the inverse find-char motion")
    end,
  },
  {
    name = "repeat last motion replays textobject selection with the captured object key",
    run = function()
      reset_case({ "alpha beta gamma" }, 1, 0)
      local original_getcharstr = vim.fn.getcharstr
      vim.fn.getcharstr = function()
        return "w"
      end

      local ok, err = pcall(function()
        helix.select_around_pair()
      end)
      vim.fn.getcharstr = original_getcharstr
      if not ok then
        error(err)
      end

      assert_equal(selection_texts(), { "alpha " }, "maw should select the first word around the cursor")
      helix.repeat_last_motion()
      assert_equal(selection_texts(), { "beta " }, "alt-dot should repeat maw with the remembered textobject key")
    end,
  },
  {
    name = "reverse repeat last motion falls back to forward replay for m-family motions",
    run = function()
      reset_case({ "alpha beta gamma" }, 1, 0)
      local original_getcharstr = vim.fn.getcharstr
      vim.fn.getcharstr = function()
        return "w"
      end

      local ok, err = pcall(function()
        helix.select_around_pair()
      end)
      vim.fn.getcharstr = original_getcharstr
      if not ok then
        error(err)
      end

      assert_equal(selection_texts(), { "alpha " }, "maw should select the first word around the cursor")
      helix.repeat_last_motion_reverse()
      assert_equal(selection_texts(), { "beta " }, "alt-shift-dot should behave like alt-dot for m-family repeats")
    end,
  },
  {
    name = "flash jump moves the primary cursor to the chosen visible word start",
    run = function()
      reset_case({ "alpha beta gamma" }, 1, 0)
      local original_getcharstr = vim.fn.getcharstr
      local inputs = { "b", "a" }
      vim.fn.getcharstr = function()
        local next_input = inputs[1]
        table.remove(inputs, 1)
        return next_input
      end

      local ok, err = pcall(function()
        helix.flash_jump()
      end)
      vim.fn.getcharstr = original_getcharstr
      if not ok then
        error(err)
      end

      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 6 }, "z should jump to the narrowed labeled visible word start")
      assert_equal(selection_texts(), {}, "z in normal mode should leave no preview selection behind")
    end,
  },
  {
    name = "flash jump can switch to a visible match in another window",
    run = function()
      vim.cmd("only")
      reset_case({ "alpha" }, 1, 0)
      local left_win = vim.api.nvim_get_current_win()
      local left_buffer = vim.api.nvim_get_current_buf()
      vim.cmd("vnew")
      local right_win = vim.api.nvim_get_current_win()
      vim.bo.filetype = "text"
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { "beta" })
      vim.api.nvim_win_set_cursor(0, { 1, 0 })
      vim.api.nvim_set_current_win(left_win)

      local original_getcharstr = vim.fn.getcharstr
      local inputs = { "b", "a" }
      vim.fn.getcharstr = function()
        local next_input = inputs[1]
        table.remove(inputs, 1)
        return next_input
      end

      local ok, err = pcall(function()
        helix.flash_jump()
      end)
      vim.fn.getcharstr = original_getcharstr
      if not ok then
        error(err)
      end

      assert_equal(vim.api.nvim_get_current_win(), right_win, "z should switch to the target window when the chosen match is visible there")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 0 }, "z should place the cursor on the chosen match in the other window")
      helix.jump_backward()
      assert_equal(vim.api.nvim_get_current_buf(), left_buffer, "Ctrl-o should reach the origin from the destination window")
      helix.jump_forward()
      assert_equal(current_lines(), { "beta" }, "Ctrl-i should return to the other buffer")
      vim.cmd("only")
    end,
  },
  {
    name = "flash jump can choose another split displaying the same match",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "alpha beta" }, 1, 0)
        local origin_win = vim.api.nvim_get_current_win()
        vim.cmd.vsplit()
        local target_win = vim.api.nvim_get_current_win()
        vim.api.nvim_set_current_win(origin_win)

        with_stubbed_getcharstr({ "b", "s" }, helix.flash_jump)
        assert_equal(vim.api.nvim_get_current_win(), target_win, "the second label should choose the other split")
        assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 6 }, "the other split should land on the shared occurrence")
      end)
    end,
  },
  {
    name = "flash jump collapses to primary and extends it in select mode",
    run = function()
      reset_case({ "alpha beta", "gamma" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("alpha|gamma")
      helix.toggle_select_mode()

      local original_getcharstr = vim.fn.getcharstr
      local inputs = { "b", "a" }
      vim.fn.getcharstr = function()
        local next_input = inputs[1]
        table.remove(inputs, 1)
        return next_input
      end

      local ok, err = pcall(function()
        helix.flash_jump()
      end)
      vim.fn.getcharstr = original_getcharstr
      if not ok then
        error(err)
      end

      assert_equal(selection_texts(), { "alpha b" }, "z in select mode should collapse to primary and extend it to the chosen target")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 6 }, "z in select mode should leave the primary cursor on the chosen target")
      assert_equal(vim.g.helix_mode_label, "SELECT", "z in select mode should stay in select mode")
      helix.jump_backward()
      assert_equal(selection_texts(), { "alpha", "gamma" }, "Ctrl-o should restore both original selections")
      assert_equal(vim.g.helix_mode_label, "SELECT", "Ctrl-o should stay in select mode")
    end,
  },
  {
    name = "flash jump reserves continuation characters before using them as labels",
    run = function()
      reset_case({ "noctalia cheatsheet chrono" }, 1, 0)
      local original_getcharstr = vim.fn.getcharstr
      local inputs = { "c", "h", nil }
      vim.fn.getcharstr = function()
        local next_input = inputs[1]
        table.remove(inputs, 1)
        return next_input
      end

      local ok, err = pcall(function()
        helix.flash_jump()
      end)
      vim.fn.getcharstr = original_getcharstr
      if not ok then
        error(err)
      end

      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 0 }, "typing z then c then h should keep narrowing instead of treating h as an immediate jump label")
    end,
  },
  {
    name = "cancelled flash jump restores the original multi-selection state",
    run = function()
      reset_case({ "alpha beta", "gamma" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("alpha|gamma")

      local original_getcharstr = vim.fn.getcharstr
      vim.fn.getcharstr = function()
        return nil
      end

      local ok, err = pcall(function()
        assert_no_jumplist_push("cancelled flash jump", helix.flash_jump)
      end)
      vim.fn.getcharstr = original_getcharstr
      if not ok then
        error(err)
      end

      assert_equal(selection_texts(), { "alpha", "gamma" }, "cancelling z should restore the original selections")
      assert_equal(all_cursor_positions(), { { 1, 5 }, { 2, 5 } }, "cancelling z should restore the original primary and secondary cursors")
      assert_equal(vim.g.helix_mode_label, "NORMAL", "cancelling z from normal mode should restore normal mode")
    end,
  },
  {
    name = "flash treesitter selects the current syntax node",
    run = function()
      reset_case({ "return foo(bar)" }, 1, 11)
      vim.bo.filetype = "lua"
      pcall(vim.treesitter.start, 0, "lua")

      local original_getcharstr = vim.fn.getcharstr
      vim.fn.getcharstr = function()
        return "a"
      end

      local ok, err = pcall(function()
        helix.flash_treesitter()
      end)
      vim.fn.getcharstr = original_getcharstr
      if not ok then
        error(err)
      end

      assert_equal(selection_texts(), { "bar" }, "Z should select the innermost treesitter node under the cursor")
      assert_equal(vim.g.helix_mode_label, "NORMAL", "Z in normal mode should keep normal mode")
    end,
  },
  {
    name = "flash treesitter stays in select mode after picking a node",
    run = function()
      reset_case({ "return foo(bar)" }, 1, 11)
      vim.bo.filetype = "lua"
      pcall(vim.treesitter.start, 0, "lua")
      helix.toggle_select_mode()

      local original_getcharstr = vim.fn.getcharstr
      vim.fn.getcharstr = function()
        return "a"
      end

      local ok, err = pcall(function()
        helix.flash_treesitter()
      end)
      vim.fn.getcharstr = original_getcharstr
      if not ok then
        error(err)
      end

      assert_equal(selection_texts(), { "bar" }, "Z in select mode should replace the primary selection with the chosen syntax node")
      assert_equal(vim.g.helix_mode_label, "SELECT", "Z in select mode should stay in select mode")
    end,
  },
  {
    name = "flash treesitter renders overlay labels on the adjacent boundary characters",
    run = function()
      reset_case({ "return foo(bar)" }, 1, 11)
      vim.bo.filetype = "lua"
      pcall(vim.treesitter.start, 0, "lua")

      local line = current_lines()[1]
      local start_col0 = assert(line:find("bar", 1, true), "expected test fixture to contain bar") - 1
      local before_col0 = start_col0 - 1
      local after_col0 = start_col0 + #"bar"
      local original_set_extmark = vim.api.nvim_buf_set_extmark
      local seen = {}

      vim.api.nvim_buf_set_extmark = function(buffer, ns, row, col, opts)
        if opts and opts.virt_text and opts.virt_text[1] and opts.virt_text[1][1] == "a" and opts.virt_text[1][2] == "HelixFlashLabel" then
          seen[string.format("%d:%d:%s", row, col, opts.virt_text_pos or "overlay")] = true
        end
        return original_set_extmark(buffer, ns, row, col, opts)
      end

      local original_getcharstr = vim.fn.getcharstr
      vim.fn.getcharstr = function()
        return "a"
      end

      local ok, err = pcall(function()
        helix.flash_treesitter()
      end)
      vim.fn.getcharstr = original_getcharstr
      vim.api.nvim_buf_set_extmark = original_set_extmark
      if not ok then
        error(err)
      end

      assert_equal(seen[string.format("0:%d:overlay", before_col0)], true, "Z should render the first treesitter label over the character before the range")
      assert_equal(seen[string.format("0:%d:overlay", after_col0)], true, "Z should also render the first treesitter label over the character after the range")
    end,
  },
  {
    name = "flash treesitter coalesces shared end-boundary labels into one extmark",
    run = function()
      reset_case({ "return foo(bar)" }, 1, 11)
      vim.bo.filetype = "lua"
      pcall(vim.treesitter.start, 0, "lua")

      local line = current_lines()[1]
      local after_col0 = assert(line:find("bar", 1, true), "expected test fixture to contain bar") + #"bar"
      local original_set_extmark = vim.api.nvim_buf_set_extmark
      local max_label_chunk_count = 0

      vim.api.nvim_buf_set_extmark = function(buffer, ns, row, col, opts)
        if row == 0 and col == after_col0 and opts and opts.virt_text and (opts.virt_text_pos or "overlay") == "overlay" then
          local all_labels = true
          for _, chunk in ipairs(opts.virt_text) do
            if chunk[2] ~= "HelixFlashLabel" then
              all_labels = false
              break
            end
          end
          if all_labels then
            max_label_chunk_count = math.max(max_label_chunk_count, #opts.virt_text)
          end
        end
        return original_set_extmark(buffer, ns, row, col, opts)
      end

      local original_getcharstr = vim.fn.getcharstr
      vim.fn.getcharstr = function()
        return "a"
      end

      local ok, err = pcall(function()
        helix.flash_treesitter()
      end)
      vim.fn.getcharstr = original_getcharstr
      vim.api.nvim_buf_set_extmark = original_set_extmark
      if not ok then
        error(err)
      end

      assert_equal(max_label_chunk_count > 1, true, "Z should coalesce labels that share the same treesitter end boundary into one extmark")
    end,
  },
  {
    name = "flash treesitter does not render the dim backdrop",
    run = function()
      reset_case({ "return foo(bar)" }, 1, 11)
      vim.bo.filetype = "lua"
      pcall(vim.treesitter.start, 0, "lua")

      local original_set_extmark = vim.api.nvim_buf_set_extmark
      local backdrop_count = 0

      vim.api.nvim_buf_set_extmark = function(buffer, ns, row, col, opts)
        if opts and opts.hl_group == "HelixFlashBackdrop" then
          backdrop_count = backdrop_count + 1
        end
        return original_set_extmark(buffer, ns, row, col, opts)
      end

      local original_getcharstr = vim.fn.getcharstr
      vim.fn.getcharstr = function()
        return "a"
      end

      local ok, err = pcall(function()
        helix.flash_treesitter()
      end)
      vim.fn.getcharstr = original_getcharstr
      vim.api.nvim_buf_set_extmark = original_set_extmark
      if not ok then
        error(err)
      end

      assert_equal(backdrop_count, 0, "Z should not dim the whole window like the word-flash picker")
    end,
  },
  {
    name = "flash treesitter renders a current range highlight",
    run = function()
      reset_case({ "return foo(bar)" }, 1, 11)
      vim.bo.filetype = "lua"
      pcall(vim.treesitter.start, 0, "lua")

      local original_set_extmark = vim.api.nvim_buf_set_extmark
      local highlighted_range_count = 0

      vim.api.nvim_buf_set_extmark = function(buffer, ns, row, col, opts)
        if opts and opts.hl_group == "HelixFlashCurrent" then
          highlighted_range_count = highlighted_range_count + 1
        end
        return original_set_extmark(buffer, ns, row, col, opts)
      end

      local original_getcharstr = vim.fn.getcharstr
      vim.fn.getcharstr = function()
        return "a"
      end

      local ok, err = pcall(function()
        helix.flash_treesitter()
      end)
      vim.fn.getcharstr = original_getcharstr
      vim.api.nvim_buf_set_extmark = original_set_extmark
      if not ok then
        error(err)
      end

      assert_equal(highlighted_range_count > 0, true, "Z should render a lightweight highlight for the current treesitter target while the picker is open")
    end,
  },
  {
    name = "flash treesitter renders a cursor-style extmark on the current target end",
    run = function()
      reset_case({ "return foo(bar)" }, 1, 11)
      vim.bo.filetype = "lua"
      pcall(vim.treesitter.start, 0, "lua")

      local line = current_lines()[1]
      local end_col0 = assert(line:find("bar", 1, true), "expected test fixture to contain bar") + #"bar" - 2
      local original_set_extmark = vim.api.nvim_buf_set_extmark
      local seen = {}

      vim.api.nvim_buf_set_extmark = function(buffer, ns, row, col, opts)
        if opts and opts.hl_group == "HelixFlashCursor" then
          seen[string.format("%d:%d", row, col)] = true
        end
        return original_set_extmark(buffer, ns, row, col, opts)
      end

      local original_getcharstr = vim.fn.getcharstr
      vim.fn.getcharstr = function()
        return "a"
      end

      local ok, err = pcall(function()
        helix.flash_treesitter()
      end)
      vim.fn.getcharstr = original_getcharstr
      vim.api.nvim_buf_set_extmark = original_set_extmark
      if not ok then
        error(err)
      end

      assert_equal(seen[string.format("0:%d", end_col0)], true, "Z should render a cursor-style highlight on the current target end boundary")
    end,
  },
  {
    name = "flash treesitter advances to the next enclosing node when the current selection already matches one",
    run = function()
      reset_case({ "return foo(bar)" }, 1, 11)
      vim.bo.filetype = "lua"
      pcall(vim.treesitter.start, 0, "lua")

      local cr = vim.api.nvim_replace_termcodes("<CR>", true, false, true)
      local original_getcharstr = vim.fn.getcharstr
      local inputs = { cr, cr }
      vim.fn.getcharstr = function()
        local next_input = inputs[1]
        table.remove(inputs, 1)
        return next_input
      end

      local ok, err = pcall(function()
        helix.flash_treesitter()
        helix.flash_treesitter()
      end)
      vim.fn.getcharstr = original_getcharstr
      if not ok then
        error(err)
      end

      assert_equal(selection_texts(), { "(bar)" }, "pressing Z then Enter twice should advance from the current node to the next enclosing syntax node")
    end,
  },
  {
    name = "flash treesitter wraps n and p navigation",
    run = function()
      reset_case({ "return foo(bar)" }, 1, 11)
      vim.bo.filetype = "lua"
      pcall(vim.treesitter.start, 0, "lua")

      local cr = vim.api.nvim_replace_termcodes("<CR>", true, false, true)
      local original_getcharstr = vim.fn.getcharstr
      local inputs = { "p", cr }
      vim.fn.getcharstr = function()
        local next_input = inputs[1]
        table.remove(inputs, 1)
        return next_input
      end

      local ok, err = pcall(function()
        helix.flash_treesitter()
      end)
      vim.fn.getcharstr = original_getcharstr
      if not ok then
        error(err)
      end

      assert_equal(selection_texts(), { "return foo(bar)" }, "p from the first Z candidate should wrap to the outermost node")

      reset_case({ "return foo(bar)" }, 1, 11)
      vim.bo.filetype = "lua"
      pcall(vim.treesitter.start, 0, "lua")

      local inputs2 = { "p", "n", cr }
      vim.fn.getcharstr = function()
        local next_input = inputs2[1]
        table.remove(inputs2, 1)
        return next_input
      end

      ok, err = pcall(function()
        helix.flash_treesitter()
      end)
      vim.fn.getcharstr = original_getcharstr
      if not ok then
        error(err)
      end

      assert_equal(selection_texts(), { "bar" }, "n should wrap back to the innermost Z candidate after p wrapped to the outermost one")
    end,
  },
  {
    name = "goto function stays on the selected function when moving backward and advances to the next function when moving forward",
    run = function()
      reset_case({
        "",
        "ChangeResult Executable::setToLive() {",
        "  if (live)",
        "    return ChangeResult::NoChange;",
        "  live = true;",
        "  return ChangeResult::Change;",
        "}",
        "",
        "ChangeResult Executable::other() {",
        "  return ChangeResult::Change;",
        "}",
      }, 1, 0)
      vim.bo.filetype = "cpp"
      pcall(vim.treesitter.start, 0, "cpp")

      helix.goto_textobject("function", "forward")
      assert_equal(selection_texts(), {
        "ChangeResult Executable::setToLive() {\n  if (live)\n    return ChangeResult::NoChange;\n  live = true;\n  return ChangeResult::Change;\n}",
      }, "]f should select the whole function definition")

      helix.goto_textobject("function", "backward")
      assert_equal(selection_texts(), {
        "ChangeResult Executable::setToLive() {\n  if (live)\n    return ChangeResult::NoChange;\n  live = true;\n  return ChangeResult::Change;\n}",
      }, "[f from an exact function selection should not descend into function.inner captures")

      helix.goto_textobject("function", "forward")
      assert_equal(selection_texts(), { "ChangeResult Executable::other() {\n  return ChangeResult::Change;\n}" }, "]f from an exact function selection should advance to the next function definition")
    end,
  },
  {
    name = "reverse repeat last motion replays goto-textobject backward",
    run = function()
      reset_case({
        "",
        "ChangeResult Executable::setToLive() {",
        "  if (live)",
        "    return ChangeResult::NoChange;",
        "  live = true;",
        "  return ChangeResult::Change;",
        "}",
        "",
        "ChangeResult Executable::other() {",
        "  return ChangeResult::Change;",
        "}",
      }, 1, 0)
      vim.bo.filetype = "cpp"
      pcall(vim.treesitter.start, 0, "cpp")

      helix.goto_textobject("function", "forward")
      helix.repeat_last_motion()
      assert_equal(selection_texts(), { "ChangeResult Executable::other() {\n  return ChangeResult::Change;\n}" }, "alt-dot after ]f should advance to the next function")

      helix.repeat_last_motion_reverse()
      assert_equal(selection_texts(), {
        "ChangeResult Executable::setToLive() {\n  if (live)\n    return ChangeResult::NoChange;\n  live = true;\n  return ChangeResult::Change;\n}",
      }, "alt-shift-dot after ]f should replay the matching [f motion")
    end,
  },
  {
    name = "goto function from inside a function body skips function.inner captures and moves to the next function",
    run = function()
      reset_case({
        "ChangeResult Executable::setToLive() {",
        "  if (live)",
        "    return ChangeResult::NoChange;",
        "  live = true;",
        "  return ChangeResult::Change;",
        "}",
        "",
        "void Executable::print(raw_ostream &os) const {",
        '  os << (live ? "live" : "dead");',
        "}",
      }, 3, 4)
      vim.bo.filetype = "cpp"
      pcall(vim.treesitter.start, 0, "cpp")

      helix.goto_textobject("function", "forward")
      assert_equal(selection_texts(), { 'void Executable::print(raw_ostream &os) const {\n  os << (live ? "live" : "dead");\n}' }, "]f from inside a function body should jump to the next function, not another statement in the current body")
    end,
  },
  {
    name = "goto function in cpp progresses from a function body to a lambda and then to the next function",
    run = function()
      reset_case({
        "ChangeResult Executable::setToLive() {",
        "  if (live)",
        "    return ChangeResult::NoChange;",
        "  live = true;",
        "  return ChangeResult::Change;",
        "}",
        "",
        "auto f = []() { return 1; };",
        "",
        "void Executable::print(raw_ostream &os) const {",
        '  os << (live ? "live" : "dead");',
        "}",
      }, 3, 4)
      vim.bo.filetype = "cpp"
      pcall(vim.treesitter.start, 0, "cpp")

      helix.goto_textobject("function", "forward")
      assert_equal(selection_texts(), { "[]() { return 1; }" }, "]f should still see the lambda as the next function-like object")

      helix.goto_textobject("function", "forward")
      assert_equal(selection_texts(), { 'void Executable::print(raw_ostream &os) const {\n  os << (live ? "live" : "dead");\n}' }, "repeating ]f after the lambda should continue to the next function definition")
    end,
  },
  {
    name = "maz and miz apply treesitter node selection to multiple cursors",
    run = function()
      reset_case({ "return foo(bar)", "return baz(qux)" }, 1, 11)
      vim.bo.filetype = "lua"
      pcall(vim.treesitter.start, 0, "lua")
      helix.copy_selection_on_adjacent_line(1)

      local original_getcharstr = vim.fn.getcharstr
      local inputs = { "z", "z", "z" }
      vim.fn.getcharstr = function()
        local next_input = inputs[1]
        table.remove(inputs, 1)
        return next_input
      end

      local ok, err = pcall(function()
        helix.select_around_pair()
        helix.select_around_pair()
        helix.select_inside_pair()
      end)
      vim.fn.getcharstr = original_getcharstr
      if not ok then
        error(err)
      end

      assert_equal(selection_texts(), { "bar", "qux" }, "maz and miz should apply the treesitter node transform to every active cursor")
      assert_equal(all_cursor_positions(), { { 1, 14 }, { 2, 14 } }, "miz should preserve one selection per active cursor")
    end,
  },
  {
    name = "cpp parameter motions use helix-style around captures with commas",
    run = function()
      reset_case({
        "void DeadCodeAnalysis::markEdgeLive(Block *from, Block *to) {",
        '  LDBG() << "Marking edge live from block " << from << " to block " << to;',
        "}",
      }, 1, 0)
      vim.bo.filetype = "cpp"
      pcall(vim.treesitter.start, 0, "cpp")

      helix.goto_textobject("parameter", "forward")
      assert_equal(selection_texts(), { "Block *from," }, "]a should select the first parameter including its trailing comma")

      helix.goto_textobject("parameter", "forward")
      assert_equal(selection_texts(), { "Block *to" }, "repeating ]a should move to the next parameter instead of stopping on the comma")

      helix.goto_textobject("parameter", "backward")
      assert_equal(selection_texts(), { "Block *from," }, "[a should move back to the previous parameter around capture")
    end,
  },
  {
    name = "parameter motions use helix-style inside captures as a fallback",
    run = function()
      reset_case({ "", "echo first second" }, 1, 0)
      vim.bo.filetype = "bash"
      pcall(vim.treesitter.start, 0, "bash")

      helix.goto_textobject("parameter", "forward")
      assert_equal(selection_texts(), { "first" }, "]a should use parameter.inside when no movement or around capture exists")

      helix.goto_textobject("parameter", "forward")
      assert_equal(selection_texts(), { "second" }, "repeating ]a should advance through inside-only parameter captures")

      helix.goto_textobject("parameter", "backward")
      assert_equal(selection_texts(), { "first" }, "[a should move back through inside-only parameter captures")
    end,
  },
  {
    name = "maa in cpp includes the trailing comma in around parameter selection",
    run = function()
      reset_case({ "void DeadCodeAnalysis::markEdgeLive(Block *from, Block *to) {", "}" }, 1, 42)
      vim.bo.filetype = "cpp"
      pcall(vim.treesitter.start, 0, "cpp")

      local original_getcharstr = vim.fn.getcharstr
      vim.fn.getcharstr = function()
        return "a"
      end

      local ok, err = pcall(function()
        helix.select_around_pair()
      end)
      vim.fn.getcharstr = original_getcharstr
      if not ok then
        error(err)
      end

      assert_equal(selection_texts(), { "Block *from," }, "maa on a cpp parameter should include the trailing comma like Helix")
    end,
  },
  {
    name = "treesitter sibling goto moves multiple cursors together",
    run = function()
      reset_case({ "return foo, bar, baz", "return one, two, three" }, 1, 8)
      vim.bo.filetype = "lua"
      pcall(vim.treesitter.start, 0, "lua")
      helix.copy_selection_on_adjacent_line(1)

      helix.goto_treesitter_sibling("forward")
      assert_equal(selection_texts(), { "bar", "two" }, "]z should move every active cursor to its next treesitter sibling")

      helix.goto_treesitter_sibling("backward")
      assert_equal(selection_texts(), { "foo", "one" }, "[z should move every active cursor to its previous treesitter sibling")
    end,
  },
  {
    name = "treesitter sibling edge goto moves multiple cursors together",
    run = function()
      reset_case({ "return foo, bar, baz", "return one, two, three" }, 1, 8)
      vim.bo.filetype = "lua"
      pcall(vim.treesitter.start, 0, "lua")
      helix.copy_selection_on_adjacent_line(1)

      helix.goto_treesitter_sibling("forward")
      helix.goto_treesitter_sibling_edge("last")
      assert_equal(selection_texts(), { "baz", "three" }, "]Z should move every active cursor to the last treesitter sibling")

      helix.goto_treesitter_sibling_edge("first")
      assert_equal(selection_texts(), { "foo", "one" }, "[Z should move every active cursor to the first treesitter sibling")
    end,
  },
  {
    name = "treesitter child goto moves multiple cursors together",
    run = function()
      reset_case({ "return foo(bar, baz)", "return qux(one, two)" }, 1, 11)
      vim.bo.filetype = "lua"
      pcall(vim.treesitter.start, 0, "lua")
      helix.copy_selection_on_adjacent_line(1)

      local original_getcharstr = vim.fn.getcharstr
      local inputs = { "z", "z", "z" }
      vim.fn.getcharstr = function()
        local next_input = inputs[1]
        table.remove(inputs, 1)
        return next_input
      end

      local ok, err = pcall(function()
        helix.select_around_pair()
        helix.select_around_pair()
        helix.goto_treesitter_child("last")
      end)
      if not ok then
        vim.fn.getcharstr = original_getcharstr
        error(err)
      end

      assert_equal(selection_texts(), { "baz", "two" }, "gZ should move every active selection to the last named child")

      ok, err = pcall(function()
        helix.select_around_pair()
        helix.goto_treesitter_child("first")
      end)
      vim.fn.getcharstr = original_getcharstr
      if not ok then
        error(err)
      end

      assert_equal(selection_texts(), { "bar", "one" }, "gz should move every active selection to the first named child after gZ moved to the last child")
      assert_equal(all_cursor_positions(), { { 1, 14 }, { 2, 14 } }, "gz and gZ should preserve one AST selection per active cursor")
    end,
  },
  {
    name = "maZ selects the largest useful ancestor instead of the whole file root",
    run = function()
      reset_case({ "return foo(bar)" }, 1, 11)
      vim.bo.filetype = "lua"
      pcall(vim.treesitter.start, 0, "lua")

      local original_getcharstr = vim.fn.getcharstr
      vim.fn.getcharstr = function()
        return "Z"
      end

      local ok, err = pcall(function()
        helix.select_around_pair()
      end)
      vim.fn.getcharstr = original_getcharstr
      if not ok then
        error(err)
      end

      assert_equal(selection_texts(), { "return foo(bar)" }, "maZ should select the largest useful ancestor below the file root")
    end,
  },
  {
    name = "maZ and miZ apply coarse treesitter selection to multiple cursors",
    run = function()
      reset_case({ "return foo(bar)", "return baz(qux)" }, 1, 11)
      vim.bo.filetype = "lua"
      pcall(vim.treesitter.start, 0, "lua")
      helix.copy_selection_on_adjacent_line(1)

      local original_getcharstr = vim.fn.getcharstr
      local inputs = { "Z", "Z" }
      vim.fn.getcharstr = function()
        local next_input = inputs[1]
        table.remove(inputs, 1)
        return next_input
      end

      local ok, err = pcall(function()
        helix.select_around_pair()
        helix.select_inside_pair()
      end)
      vim.fn.getcharstr = original_getcharstr
      if not ok then
        error(err)
      end

      assert_equal(selection_texts(), { "return foo(bar)", "return baz(qux)" }, "maZ and miZ should apply the coarse treesitter selection to every active cursor")
      assert_equal(all_cursor_positions(), { { 1, 15 }, { 2, 15 } }, "coarse AST selection should preserve one selection per active cursor")
    end,
  },
  {
    name = "trim selection removes surrounding spaces and blank lines",
    run = function()
      reset_case({ "", "  alpha  ", "" }, 1, 0)
      helix.select_whole_buffer()
      helix.trim_current_preview_selection()
      assert_equal(selection_texts(), { "alpha" }, "_ should trim whitespace and newline-only edges from the selection")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 2, 6 }, "_ should leave the cursor on the trimmed selection end")
    end,
  },
  {
    name = "select whole buffer selects a present final newline",
    run = function()
      reset_case({ "abc", "def" }, 1, 0)
      vim.bo.endofline = true
      helix.select_whole_buffer()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 2, 3 }, "% should leave the cursor on the final newline")
      assert_equal(selection_texts(), { "abc\ndef\n" }, "% should include the final newline")

      reset_case({ "abc", "def" }, 1, 0)
      helix.select_whole_buffer()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 2, 2 }, "% should land on the last grapheme without a final newline")
      assert_equal(selection_texts(), { "abc\ndef" }, "% should select the unterminated buffer")
    end,
  },
  {
    name = "counted gg goes to counted line start and merges cursors",
    run = function()
      reset_case({ "one", "two", "three", "four" }, 3, 1)
      helix.copy_selection_on_adjacent_line(1)
      feed("2gg")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 2, 0 }, "2gg should land on the start of line 2")
      assert_equal(all_cursor_positions(), { { 2, 1 } }, "2gg should merge multiple cursors onto the same line start")
    end,
  },
  {
    name = "control u can move cursor to first line",
    run = function()
      local lines = {}
      for index = 1, 40 do
        lines[index] = "line " .. index
      end
      reset_case(lines, 5, 0)
      helix.scroll_half_page(-1)
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 0 }, "control-u should allow the cursor to reach the first line")
    end,
  },
  {
    name = "paragraph motions leave selections",
    run = function()
      reset_case({ "", "", "alpha", "beta", "", "gamma", "delta", "", "zeta" }, 1, 0)
      helix.goto_paragraph("forward")
      assert_equal(selection_texts(), { "\n\n" }, "]p should treat leading blank lines as one block")

      helix.goto_paragraph("forward")
      assert_equal(selection_texts(), { "alpha\nbeta\n\n" }, "next ]p should select the next paragraph and its separator")

      helix.goto_paragraph("forward")
      assert_equal(selection_texts(), { "gamma\ndelta\n\n" }, "further ]p should continue paragraph by paragraph")

      reset_case({ "", "", "alpha", "beta", "", "gamma", "delta", "", "zeta" }, 6, 0)
      helix.goto_paragraph("backward")
      assert_equal(selection_texts(), { "alpha\nbeta\n\n" }, "[p should select the previous paragraph and its separator")

      reset_case({ "", "", "alpha", "beta", "", "gamma", "delta", "", "zeta" }, 5, 0)
      helix.goto_paragraph("backward")
      assert_equal(selection_texts(), { "alpha\nbeta\n\n" }, "[p from a separator should select the previous paragraph and its separator")
    end,
  },
  {
    name = "paragraph motions extend in select mode",
    run = function()
      reset_case({ "one", "", "two", "", "three", "" }, 3, 0)
      helix.goto_paragraph("forward")
      helix.toggle_select_mode()
      helix.goto_paragraph("forward")
      assert_equal(selection_texts(), { "two\n\nthree\n" }, "]p in select mode should extend through the next paragraph")
    end,
  },
  {
    name = "paragraph motion from blank line includes final paragraph at eof",
    run = function()
      reset_case({ "intro", "", "Notes:", "- one", "- two" }, 2, 0)
      leave_single_preview_active()
      helix.goto_paragraph("forward")
      assert_equal(selection_texts(), { "Notes:\n- one\n- two" }, "]p from a separator before the final paragraph should include the paragraph through eof")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 5, 4 }, "]p should leave the cursor on the last grapheme of an unterminated paragraph")
    end,
  },
  {
    name = "next paragraph includes a trailing blank line at EOF",
    run = function()
      reset_case({ "final paragraph", "" }, 1, 0)
      vim.bo.endofline = true
      helix.goto_paragraph("forward")
      assert_equal(selection_texts(), { "final paragraph\n\n" }, "]p should include the last separator")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 2, 0 }, "]p should land on the last newline")

      reset_case({ "final paragraph", "\r" }, 1, 0)
      helix.goto_paragraph("forward")
      assert_equal(selection_texts(), { "final paragraph\n\r" }, "]p should include an unterminated separator")
      assert_equal(helix.current_selection().ranges[1]:cursor(), { 2, 1 }, "]p should land on the last cell")

      reset_case({ "first", "", "last", "" }, 1, 0)
      vim.bo.endofline = true
      helix.goto_paragraph("forward")
      helix.repeat_last_motion()
      assert_equal(selection_texts(), { "last\n\n" }, "repeat should include the last separator")

      reset_case({ "first", "", "last" }, 1, 0)
      helix.goto_paragraph("forward")
      assert_equal(selection_texts(), { "first\n\n" }, "the next paragraph can start on the last row")
    end,
  },
  {
    name = "repeat last motion replays paragraph motion",
    run = function()
      reset_case({ "one", "", "two", "", "three", "" }, 1, 0)
      helix.goto_paragraph("forward")
      assert_equal(selection_texts(), { "one\n\n" }, "]p should first select the current paragraph and separator")

      helix.repeat_last_motion()
      assert_equal(selection_texts(), { "two\n\n" }, "alt-dot should repeat the last paragraph motion")
    end,
  },
  {
    name = "counted paragraph motions select across runs and retain their count on repeat",
    run = function()
      reset_case({ "one", "", "two", "", "three", "", "four", "", "five", "", "six", "", "seven", "" }, 1, 0)
      feed("2]p")
      assert_equal(selection_texts(), { "one\n\ntwo\n\n" }, "the count applies from the current paragraph")
      feed("2<M-.>")
      assert_equal(selection_texts(), { "five\n\nsix\n\n" }, "each repeat uses the original count")
      feed("<M-S-.>")
      assert_equal(selection_texts(), { "five\n\nsix\n\n" }, "reverse repeat retains the count and the directed endpoints")
      assert_equal(helix.primary_range():direction(), -1, "backward paragraphs should leave the cursor at the start")
    end,
  },
  {
    name = "counted diagnostics advance from the selected range's cursor",
    run = function()
      reset_case({ "p∀xyz" }, 1, 0)
      local namespace = vim.api.nvim_create_namespace("motion-test-diagnostic-count")
      vim.diagnostic.set(namespace, 0, {
        { lnum = 0, col = 1, end_lnum = 0, end_col = 5, message = "wide range" },
        { lnum = 0, col = 2, end_lnum = 0, end_col = 4, message = "same grapheme" },
        { lnum = 0, col = 4, end_lnum = 0, end_col = 5, message = "nested range" },
        { lnum = 0, col = 5, end_lnum = 0, end_col = 6, message = "following range" },
      })
      feed("2]d")
      assert_equal(selection_texts(), { "y" }, "2]d should continue from the first diagnostic's end")
      feed("[d")
      assert_equal(selection_texts(), { "x" }, "[d should visit the nearest preceding diagnostic")
      feed("[d")
      assert_equal(selection_texts(), { "∀x" }, "diagnostics inside the same grapheme should share a stop")
      assert_equal(helix.primary_range():direction(), -1, "a backward jump should preserve its direction")
      vim.diagnostic.reset(namespace, 0)
    end,
  },
  {
    name = "repeat last motion replays diagnostic goto",
    run = function()
      reset_case({ "alpha", "oops", "beta", "warn" }, 1, 0)
      local ns = vim.api.nvim_create_namespace("motion-test-diagnostic-repeat")
      vim.diagnostic.set(ns, 0, {
        {
          lnum = 1,
          col = 0,
          end_lnum = 1,
          end_col = 4,
          message = "oops",
          severity = vim.diagnostic.severity.ERROR,
        },
        {
          lnum = 3,
          col = 0,
          end_lnum = 3,
          end_col = 4,
          message = "warn",
          severity = vim.diagnostic.severity.WARN,
        },
      })

      helix.goto_diagnostic("forward")
      assert_equal(selection_texts(), { "oops" }, "]d should select the next diagnostic range")

      helix.repeat_last_motion()
      assert_equal(selection_texts(), { "warn" }, "alt-dot should repeat the last diagnostic motion")
    end,
  },
  {
    name = "counted diagnostic repeat advances once per step and records intermediate selections",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "start", "one", "δύο", "three", "four", "five" }, 1, 0)
        local ns = vim.api.nvim_create_namespace("motion-test-counted-diagnostic-repeat")
        local diagnostics = {}
        for row = 2, 6 do
          diagnostics[#diagnostics + 1] = { lnum = row - 1, col = 0, message = tostring(row) }
        end
        vim.diagnostic.set(ns, 0, diagnostics)

        local get_diagnostics = vim.diagnostic.get
        local open_float = vim.diagnostic.open_float
        local reads, floats = 0, 0
        vim.diagnostic.get = function(...)
          reads = reads + 1
          return get_diagnostics(...)
        end
        vim.diagnostic.open_float = function()
          floats = floats + 1
        end
        local ok, err = pcall(feed, "]d3<M-.>")
        vim.diagnostic.get, vim.diagnostic.open_float = get_diagnostics, open_float
        assert(ok, err)
        assert_equal(helix.primary_range():cursor(), { 5, 1 }, "3 Alt-dot should advance three diagnostics")
        assert_equal({ reads, floats }, { 2, 2 }, "each mapping should read diagnostics and display a float once")
        local recorded = {}
        for _, item in ipairs(jumplist_items()) do
          recorded[#recorded + 1] = item.cursor_pos[1]
        end
        assert_equal(recorded, { 4, 3, 2, 1 }, "repeat should save each selection along the way")

        feed("2<M-S-.>")
        assert_equal(helix.primary_range():cursor(), { 3, 1 }, "reverse should visit two preceding diagnostics")
        feed("<M-.>")
        assert_equal(helix.primary_range():cursor(), { 4, 1 }, "reverse should preserve the remembered direction")
        vim.diagnostic.reset(ns, 0)
      end)
    end,
  },
  {
    name = "ensure forward selection direction restores forward cursor",
    run = function()
      reset_case({ "abc" }, 1, 0)
      helix.select_whole_buffer()
      helix.flip_selection_direction()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 0 }, "flipped selection should place the cursor at the start")
      helix.ensure_forward_selection_direction()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 2 }, "ensure forward should place the cursor on the last grapheme")
    end,
  },
  {
    name = "ampersand aligns single selection column across rows",
    run = function()
      reset_case({ "a = 1", "bbbb = 2" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("[=]")
      feed("&")
      assert_equal(current_lines(), { "a    = 1", "bbbb = 2" }, "& should pad earlier rows so the selected columns align")
      assert_equal(all_cursor_positions(), { { 1, 6 }, { 2, 6 } }, "& should keep both selections on the aligned column")
    end,
  },
  {
    name = "ampersand aligns repeated selection columns independently",
    run = function()
      reset_case({ "a=1,bb=2", "long=3,c=4" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("[=]")
      feed("&")
      assert_equal(current_lines(), { "a   =1,bb=2", "long=3,c =4" }, "& should align each selection column group separately")
      assert_equal(all_cursor_positions(), { { 1, 5 }, { 1, 10 }, { 2, 5 }, { 2, 10 } }, "& should preserve the grouped selection columns after padding")
    end,
  },
  {
    name = "ampersand measures directed boundaries and preserves touching ranges",
    run = function()
      reset_case({ "a界X", "bbbb=X" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("[界=]")
      feed("&")
      assert_equal(current_lines(), { "a  界X", "bbbb=X" }, "the forward head should include the entire wide grapheme")

      reset_case({ "a==", "bbbb=    =" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("[=]")
      feed("&")
      assert_equal(current_lines(), { "a   =    =", "bbbb=    =" }, "each gap should be padded independently")
      assert_equal(selection_texts(), { "=", "=", "=", "=" }, "padding at a shared boundary should preserve both selections")
    end,
  },
  {
    name = "ampersand rejects selected line breaks and moves insertion points after padding",
    run = function()
      reset_case({ "a", "  long" }, 1, 0)
      vim.bo.endofline = true
      helix.select_whole_buffer()
      helix.select_regex_matches("\\n")
      feed("v&")
      assert_equal(current_lines(), { "a", "  long" }, "a selected newline should make alignment decline the edit")
      assert_equal(vim.g.helix_mode_label, "SELECT", "rejected alignment should keep Select mode")

      feed("<Esc>")
      helix.select_whole_buffer()
      helix.select_regex_matches("$")
      feed("&")
      assert_equal(current_lines(), { "a     ", "  long" }, "alignment should pad an empty selection at the end of a line")
      assert_equal(helix.current_selection().ranges[1].head.col, 6, "the empty selection should follow its padding")
    end,
  },
  {
    name = "change motions extend in select mode",
    run = function()
      with_stubbed_hunks({ { added = { start = 2, count = 2 } } }, function()
        reset_case({ "one", "two", "three", "four" }, 1, 0)
        helix.toggle_select_mode()
        helix.goto_change("next")
        assert_equal(selection_texts(), { "one\ntwo\nthree\n" }, "]g in select mode should extend from the anchor through the hunk")

        reset_case({ "one", "two", "three", "four" }, 4, 0)
        helix.toggle_select_mode()
        helix.goto_change("prev")
        assert_equal(selection_texts(), { "two\nthree\nf" }, "[g in select mode should extend to the start of the previous hunk")
      end)
    end,
  },
  {
    name = "change repeats retain the original count in both directions",
    run = function()
      reset_case({ "zero", "one", "gap", "two", "gap", "three", "gap", "four", "gap", "five", "end" }, 1, 0)
      local hunks = {}
      for row = 2, 10, 2 do
        hunks[#hunks + 1] = { added = { start = row, count = 1 } }
      end
      with_stubbed_hunks(hunks, function()
        feed("2]g")
        assert_equal(selection_texts(), { "two\n" }, "select the second following hunk")
        feed("2<M-.>")
        assert_equal(selection_texts(), { "five\n" }, "repeat the original count and stop at the last hunk")
        feed("<M-S-.>")
        assert_equal(selection_texts(), { "three\n" }, "reverse repeat keeps the original count")
        feed("[G<M-.>")
        assert_equal(selection_texts(), { "three\n" }, "an edge jump preserves the preceding repeatable motion")
      end)
    end,
  },
  {
    name = "deletion hunks select a cell at the deletion boundary",
    run = function()
      reset_case({ "unchanged", "界 text", "tail" }, 1, 0)
      vim.bo.endofline = true
      with_stubbed_hunks({ { added = { start = 1, count = 0 } }, { added = { start = 3, count = 0 } } }, function()
        feed("]g")
        assert_equal(selection_texts(), { "界" }, "use the first grapheme after the deletion")
        feed("]G")
        assert_equal(helix.primary_range():from(), position.boundary(4, 0), "the final deletion is at logical EOF")
        assert(helix.primary_range():is_empty(), "a deletion at logical EOF has no following cell")
      end)
    end,
  },
  {
    name = "delete and change without yanking preserve unnamed register",
    run = function()
      reset_case({ "saved" }, 1, 0)
      helix.select_whole_buffer()
      helix.yank_selection('"')

      reset_case({ "abc" }, 1, 0)
      helix.select_whole_buffer()
      helix.delete("_")
      assert_equal(current_lines(), { "" }, "alt-d behavior should delete the selection")

      reset_case({ "x" }, 1, 0)
      helix.replace_selection_with_yank('"')
      assert_equal(current_lines(), { "saved" }, "alt-d behavior should not clobber the unnamed register")

      reset_case({ "saved2" }, 1, 0)
      helix.select_whole_buffer()
      helix.yank_selection('"')

      reset_case({ "abc" }, 1, 0)
      helix.select_whole_buffer()
      helix.change_selection("_")
      assert_equal(current_lines(), { "" }, "alt-c behavior should delete the selection before insert")

      reset_case({ "x" }, 1, 0)
      helix.replace_selection_with_yank('"')
      assert_equal(current_lines(), { "saved2" }, "alt-c behavior should not clobber the unnamed register")
    end,
  },
  {
    name = "leader R clipboard replacement uses per-cursor values",
    run = function()
      reset_case({ "a b c" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("[abc]")
      helix.yank_selection("+")

      reset_case({ "x x x" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("x")
      helix.replace_selection_with_yank("+")

      assert_equal(current_lines(), { "a b c" }, "clipboard replacement should map one clipboard value per cursor")
    end,
  },
  {
    name = "leader Y yanks only primary selection to clipboard",
    run = function()
      reset_case({ "a b c" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("[abc]")
      helix.yank_primary_selection("+")

      reset_case({ "x x x" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("x")
      helix.replace_selection_with_yank("+")

      assert_equal(current_lines(), { "a a a" }, "leader Y should put only the primary selection in the clipboard register")
    end,
  },
  {
    name = "yank in select mode exits to normal mode",
    run = function()
      reset_case({ "aa aa" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("aa")
      helix.toggle_select_mode()

      local seen = capture_echo(function()
        helix.yank_selection('"')
      end)

      assert_equal(selection_texts(), { "aa", "aa" }, "y in select mode should keep the active selections")
      assert_equal(seen[#seen], 'yanked 2 selections to register "', "y in select mode should report the yank destination")
      assert_equal(vim.g.helix_mode_label, "NORMAL", "y in select mode should leave select mode")
    end,
  },
  {
    name = "clipboard yank in select mode exits to normal mode",
    run = function()
      reset_case({ "aa aa" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("aa")
      helix.toggle_select_mode()

      local seen = capture_echo(function()
        helix.yank_selection("+")
      end)

      assert_equal(selection_texts(), { "aa", "aa" }, "clipboard yank in select mode should keep the active selections")
      assert_equal(seen[#seen], "yanked 2 selections to register +", "clipboard yank in select mode should report the yank destination")
      assert_equal(vim.g.helix_mode_label, "NORMAL", "clipboard yank in select mode should leave select mode")
    end,
  },
  {
    name = "selected register appears in lualine state and clears",
    run = function()
      reset_case({ "abc" }, 1, 0)
      local register_component = require("lualine").get_config().sections.lualine_x[2]

      assert_equal(register_component.cond(), false, "lualine register indicator should be absent before selecting a register")
      helix.select_register("a")

      assert_equal(vim.g.helix_selected_register, "a", "register selection should set the shared lualine state")
      assert_equal(register_component.cond(), true, "lualine register indicator should activate when a register is selected")
      assert_equal(register_component[1](), "reg=a", "lualine should render the selected register indicator")

      helix.clear_selected_register()
      assert_equal(vim.g.helix_selected_register, nil, "clearing the selected register should clear the shared lualine state")
      assert_equal(register_component.cond(), false, "lualine register indicator should disappear after clearing")
    end,
  },
  {
    name = "a queued register prefix survives cleanup for the previous command",
    run = function()
      for _, name in ipairs({ "a", "b" }) do
        reset_case({ "ab" }, 1, 0)
        helix.yank_selection("b")
        feed('"ay"' .. name)
        assert_equal(vim.g.helix_selected_register, name, "the newer prefix should survive scheduled cleanup")
        feed("p")
        assert_equal(current_lines(), { "aab" }, "the following command should use the pending register")
        assert_equal(vim.g.helix_selected_register, nil, "the completed command should clear the register")
      end
    end,
  },
  {
    name = "default quote register popup item keeps the quote key",
    run = function()
      reset_case({ "abc" }, 1, 0)
      helix.yank_selection('"')

      local quote_entry = which_key_entry('"')
      assert(quote_entry ~= nil, "default quote register should be listed after a yank")

      local quote_item = which_key_item('"')
      assert(quote_item ~= nil, "default quote register should be exposed as a plugin popup item")
      assert_equal(quote_item.key, '"', "default quote register popup item should keep the quote key")
      assert_equal(quote_item.value, "a", "default quote register popup item should keep the plain preview contents")
      assert(type(quote_item.action) == "function", "default quote register popup item should keep a callable selection action")
    end,
  },
  {
    name = "special registers keep label-only picker descriptions",
    run = function()
      reset_case({ "abc" }, 1, 0)

      local index_entry = which_key_entry("#")
      assert(index_entry ~= nil, "selection-index register should always be listed")
      assert_equal(index_entry.desc, "<selection indices>", "special register descriptions should omit live contents")
    end,
  },
  {
    name = "symbol registers appear in the picker after writes",
    run = function()
      reset_case({ "abc" }, 1, 0)
      helix.yank_selection("$")

      local symbol_entry = which_key_entry("$")
      assert(symbol_entry ~= nil, "printable symbol registers should appear in the picker after storing text")
      assert_equal(symbol_entry.desc, "a", "symbol register picker entries should show the stored preview text")

      local symbol_item = which_key_item("$")
      assert(symbol_item ~= nil, "printable symbol registers should also appear in the popup item list")
      assert_equal(symbol_item.key, "$", "symbol register popup items should keep the original symbol key")
      assert_equal(symbol_item.value, "a", "symbol register popup items should keep the stored preview text")
    end,
  },
  {
    name = "special registers stay in a fixed tail order",
    run = function()
      reset_case({ "abc" }, 1, 0)
      helix.yank_selection('"')
      helix.yank_selection("$")

      assert(vim.tbl_contains(require("which-key.config").sort, "order"), "which-key sort should include order so plugin panels preserve explicit item ordering")

      local items = helix.which_key_register_items()
      local tail = {}
      for index = math.max(#items - 5, 1), #items do
        tail[#tail + 1] = items[index].key
      end

      assert_equal(tail, { "_", "#", ".", "%", "+", "*" }, "special registers should remain grouped at the end of the popup item list in the configured order")
    end,
  },
  {
    name = "colon register exposes the last executed command",
    run = function()
      reset_case({ "abc" }, 1, 0)
      local keys = vim.api.nvim_replace_termcodes(":set number<CR>", true, false, true)
      vim.api.nvim_feedkeys(keys, "xt", false)
      vim.wait(100)

      assert_equal(helix.read_register(":"), { "set number" }, "colon register should read the last interactive Ex command")

      local colon_entry = which_key_entry(":")
      assert(colon_entry ~= nil, "colon register should be listed in which-key registers")
      assert(colon_entry.desc:find("set number", 1, true), "colon register preview should show the last executed command")
    end,
  },
  {
    name = "colon register remains writable like a normal register",
    run = function()
      reset_case({ "abc" }, 1, 0)
      helix.yank_selection(":")

      assert_equal(helix.read_register(":"), { "a" }, "colon register should accept ordinary register writes")

      local colon_entry = which_key_entry(":")
      assert(colon_entry ~= nil, "colon register should still be listed after an explicit write")
      assert(colon_entry.desc:find("a", 1, true), "colon register preview should show explicitly written contents")
    end,
  },
  {
    name = "selected percent register escapes for lualine",
    run = function()
      reset_case({ "abc" }, 1, 0)
      local register_component = require("lualine").get_config().sections.lualine_x[2]

      local ok, err = pcall(helix.select_register, "%")
      assert_equal(ok, true, "selecting the percent register should not break lualine refresh: " .. tostring(err))
      assert_equal(vim.g.helix_selected_register, "%", "percent register selection should still preserve the raw register name")
      assert_equal(register_component.cond(), true, "percent register should still activate the lualine indicator")
      assert_equal(register_component[1](), "reg=%%", "lualine register indicator should escape percent for statusline rendering")
    end,
  },
  {
    name = "helix macro record and replay use custom registers",
    run = function()
      reset_case({ "one", "two", "three" }, 1, 0)
      local lualine_x = require("lualine").get_config().sections.lualine_x
      local recording_component = lualine_x[1]
      local register_component = lualine_x[2]

      assert_equal(recording_component.cond(), false, "recording indicator should be absent before macro recording starts")
      assert_equal(register_component.cond(), false, "selected register indicator should be absent before selecting a register")

      helix.select_register("a")
      assert_equal(register_component.cond(), true, "selected register indicator should activate when a register is selected")
      assert_equal(register_component[1](), "reg=a", "selected register indicator should show the chosen register before recording")

      helix.record_macro()
      assert_equal(vim.g.helix_macro_recording_register, "a", "macro recording should set shared lualine recording state")
      assert_equal(recording_component.cond(), true, "recording indicator should activate during macro recording")
      assert_equal(recording_component[1](), "[a]", "recording indicator should render the Helix target register")
      feed("j")
      local seen = capture_echo(function()
        helix.record_macro()
      end)

      assert_equal(seen[#seen], "Recorded to register [a]", "Q should store the recorded macro in the selected helix register")
      assert_equal(vim.g.helix_macro_recording_register, nil, "macro recording state should clear after recording stops")
      assert_equal(recording_component.cond(), false, "recording indicator should disappear after macro recording stops")
      local user_entry = which_key_entry("a")
      assert(user_entry ~= nil, "recorded macro register should appear in the register list")
      assert(user_entry.desc:find("j", 1, true), "recorded macro register preview should show the macro contents")
      assert(not user_entry.desc:find("Q", 1, true), "recorded macro preview should not include the stop-recording key")
      local at_entry = which_key_entry("@")
      assert(at_entry == nil, "at register should stay empty when recording into an explicitly selected register")

      reset_case({ "one", "two", "three" }, 1, 0)
      helix.select_register("a")
      helix.replay_macro()
      assert_equal(vim.api.nvim_win_get_cursor(0), { 2, 0 }, "q should replay the macro from the selected helix register")
    end,
  },
  {
    name = "uppercase macro registers are independent of native register contents",
    run = function()
      reset_case({ "one two three" }, 1, 0)
      local saved = vim.fn.getreginfo("b")
      vim.fn.setreg("b", "2l", "v")
      feed('"BQwQ')
      local macro, native = helix.read_register("B"), vim.fn.getreg("b")
      vim.fn.setreg("b", saved)

      assert_equal(macro, { "w" }, "an uppercase target should store only the recorded keys")
      assert_equal(native, "2l", "the native register should be restored verbatim")
    end,
  },
  {
    name = "a direct macro stop preserves the final key and recent native register edits",
    run = function()
      reset_case({ "one two three" }, 1, 0)
      local saved = vim.fn.getreginfo("b")
      vim.fn.setreg("b", "old", "v")
      helix.select_register("B")
      helix.record_macro()
      feed("rQ")
      vim.fn.setreg("b", { "updated", "block" }, "\0227")
      local updated = vim.fn.getreginfo("b")
      helix.record_macro()
      local macro, native = helix.read_register("B"), vim.fn.getreginfo("b")
      vim.fn.setreg("b", saved)

      assert_equal(macro, { "rQ" }, "only a mapped stop contributes a Q to remove")
      assert_equal(native, updated, "stopping should preserve values and register type at the end of recording")
      reset_case({ "one two three" }, 1, 0)
      feed('"Bq')
      assert_equal(current_lines(), { "Qne two three" }, "the final operand should survive replay")
    end,
  },
  {
    name = "a native macro stop clears the Helix recording indicator",
    run = function()
      reset_case({ "one two three" }, 1, 0)
      local saved = vim.fn.getreginfo("b")
      helix.select_register("b")
      helix.record_macro()
      feed("w")
      vim.cmd.normal({ args = { "q" }, bang = true })
      local native = vim.fn.getreg("b")
      vim.fn.setreg("b", saved)
      assert_equal(vim.g.helix_macro_recording_register, nil, "RecordingLeave should clear the statusline indicator")
      assert_equal(native, "w", "a native stop should complete the native recording")
    end,
  },
  {
    name = "rotate selections changes primary selection in buffer order",
    run = function()
      reset_case({ "aa", "bb", "cc" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("aa|bb|cc")

      helix.rotate_selections("forward")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 2, 1 }, ") should move the primary selection to the next selection in buffer order")
      assert_equal(selection_texts(), { "aa", "bb", "cc" }, ") should not change selection contents")

      helix.rotate_selections("backward")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 1 }, "( should move the primary selection back in buffer order")
      assert_equal(selection_texts(), { "aa", "bb", "cc" }, "( should still leave selection contents unchanged")
    end,
  },
  {
    name = "rotation counts wrap forward and saturate backward",
    run = function()
      reset_case({ "aa bb cc" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("aa|bb|cc")

      feed("4)")
      assert_equal(helix.primary_range():text(), "bb", "4) should advance one selection modulo three")
      feed("4(")
      assert_equal(helix.primary_range():text(), "bb", "4( should saturate at one full cycle")
      feed("(")
      assert_equal(helix.primary_range():text(), "aa", "an uncounted ( should move back one selection")
    end,
  },
  {
    name = "comma leaves the cursor of the backward primary selection",
    run = function()
      reset_case({ "aa 界b cc" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("aa|界b|cc")
      feed(")v<A-;>,")

      assert_equal(selection_texts(), {}, ", should clear the preview")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 3 }, ", should leave the cursor at the primary head")
      assert_equal(vim.g.helix_mode_label, "NORMAL", ", should exit select mode")
    end,
  },
  {
    name = "rotate selection contents reorders texts and primary together",
    run = function()
      reset_case({ "aa", "bb", "cc" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("aa|bb|cc")

      feed("<A-)>")
      assert_equal(current_lines(), { "cc", "aa", "bb" }, "alt-) should rotate selected texts forward")
      assert_equal(selection_texts(), { "cc", "aa", "bb" }, "alt-) should keep selections on the rotated texts")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 2, 1 }, "alt-) should move the primary selection with its original content")
      assert_equal(vim.g.helix_mode_label, "NORMAL", "rotating selection contents should not enter select mode")

      feed("<A-(>")
      assert_equal(current_lines(), { "aa", "bb", "cc" }, "alt-( should rotate selected texts backward")
      assert_equal(selection_texts(), { "aa", "bb", "cc" }, "alt-( should restore the original selected texts")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 1 }, "alt-( should restore the original primary selection")
      assert_equal(vim.g.helix_mode_label, "NORMAL", "rotating selection contents backward should stay in normal mode")
    end,
  },
  {
    name = "rotating adjacent contents keeps both selections through undo and redo",
    run = function()
      reset_case({ "ab!" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("a|b")

      feed("v<A-)>")
      assert_equal(current_lines(), { "ba!" }, "rotation should swap the adjacent bytes")
      assert_equal(selection_texts(), { "b", "a" }, "the rotated ranges should remain adjacent")
      assert_equal(helix.current_selection().primary_index, 2, "the primary should follow the rotated content")
      assert_equal(vim.g.helix_mode_label, "SELECT", "rotation should keep Select mode")

      feed("u")
      assert_equal(current_lines(), { "ab!" }, "undo should restore both bytes")
      assert_equal(selection_texts(), { "a", "b" }, "undo should restore the separate ranges")
      assert_equal(helix.current_selection().primary_index, 1, "undo should restore the original primary")
      assert_equal(vim.g.helix_mode_label, "SELECT", "undo should keep Select mode")

      feed("U")
      assert_equal(current_lines(), { "ba!" }, "redo should reproduce the rotated bytes")
      assert_equal(selection_texts(), { "b", "a" }, "redo should restore both rotated ranges")
      assert_equal(helix.current_selection().primary_index, 2, "redo should restore the rotated primary")
      assert_equal(vim.g.helix_mode_label, "SELECT", "redo should keep Select mode")

      feed("<A-u><A-U>")
      assert_equal(selection_texts(), { "b", "a" }, "earlier and later should recover the same rotated ranges")
      assert_equal(vim.g.helix_mode_label, "SELECT", "earlier and later should keep Select mode")
    end,
  },
  {
    name = "toggle comments comments and uncomments selections while leaving select mode",
    run = function()
      reset_case({ "alpha", "beta" }, 1, 0)
      vim.bo.commentstring = "-- %s"
      helix.select_whole_buffer()
      helix.select_regex_matches("alpha|beta")
      helix.toggle_select_mode()

      helix.toggle_comments()
      assert_equal(current_lines(), { "-- alpha", "-- beta" }, "toggle comments should comment the selected lines")
      assert_equal(selection_texts(), { "alpha", "beta" }, "toggle comments should keep selections on the original text")
      assert_equal(vim.g.helix_mode_label, "NORMAL", "toggle comments should leave select mode")

      helix.toggle_comments()
      assert_equal(current_lines(), { "alpha", "beta" }, "toggle comments should uncomment already commented lines")
      assert_equal(selection_texts(), { "alpha", "beta" }, "uncommenting should still preserve the selections")
      assert_equal(vim.g.helix_mode_label, "NORMAL", "uncommenting should stay in normal mode")
    end,
  },
  {
    name = "toggle line comments comments and uncomments selections while leaving select mode",
    run = function()
      reset_case({ "alpha", "beta" }, 1, 0)
      vim.bo.commentstring = "-- %s"
      helix.select_whole_buffer()
      helix.select_regex_matches("alpha|beta")
      helix.toggle_select_mode()

      helix.toggle_line_comments()
      assert_equal(current_lines(), { "-- alpha", "-- beta" }, "toggle line comments should comment the selected lines")
      assert_equal(selection_texts(), { "alpha", "beta" }, "toggle line comments should keep selections on the original text")
      assert_equal(vim.g.helix_mode_label, "NORMAL", "toggle line comments should leave select mode")

      helix.toggle_line_comments()
      assert_equal(current_lines(), { "alpha", "beta" }, "toggle line comments should uncomment already commented lines")
      assert_equal(selection_texts(), { "alpha", "beta" }, "uncommenting line comments should still preserve the selections")
      assert_equal(vim.g.helix_mode_label, "NORMAL", "uncommenting line comments should stay in normal mode")
    end,
  },
  {
    name = "toggle block comments wraps and unwraps selections while leaving select mode",
    run = function()
      reset_case({ "alpha" }, 1, 0)
      vim.bo.commentstring = "// %s"
      vim.bo.comments = "sO:* -,mO:*  ,exO:*/,s1:/*,mb:*,ex:*/,://"
      helix.select_whole_buffer()
      helix.select_regex_matches("alpha")
      helix.toggle_select_mode()

      helix.toggle_block_comments()
      assert_equal(current_lines(), { "/*alpha*/" }, "toggle block comments should wrap the selected text")
      assert_equal(selection_texts(), { "alpha" }, "toggle block comments should keep the selection on the original text")
      assert_equal(vim.g.helix_mode_label, "NORMAL", "toggle block comments should leave select mode")

      helix.toggle_block_comments()
      assert_equal(current_lines(), { "alpha" }, "toggle block comments should unwrap an already block-commented selection")
      assert_equal(selection_texts(), { "alpha" }, "unwrapping block comments should still preserve the selection")
      assert_equal(vim.g.helix_mode_label, "NORMAL", "unwrapping block comments should stay in normal mode")
    end,
  },
  {
    name = "block comments use an end token without the x flag",
    run = function()
      reset_case({ "left alpha right" }, 1, 0)
      vim.bo.commentstring = "<!-- %s -->"
      vim.bo.comments = "s:<!--,m:    ,e:-->"
      helix.select_regex_matches("alpha")

      helix.toggle_block_comments()
      assert_equal(current_lines(), { "left <!--alpha--> right" }, "e: should supply the closing block token")
      helix.toggle_block_comments()
      assert_equal(current_lines(), { "left alpha right" }, "uncomment should remove only the selected pair")
      assert_equal(selection_texts(), { "alpha" }, "block comment toggles should retain the selection")
    end,
  },
  {
    name = "increment and decrement preserve integer formatting and leave select mode",
    run = function()
      reset_case({ "099", "0xff", "0b0011", "1_999" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("099|0xff|0b0011|1_999")
      helix.toggle_select_mode()

      helix.increment()
      assert_equal(current_lines(), { "100", "0x100", "0b0100", "2_000" }, "control-a should increment decimal, hex, binary, and underscored integers")
      assert_equal(selection_texts(), { "100", "0x100", "0b0100", "2_000" }, "control-a should keep selections on the incremented values")
      assert_equal(vim.g.helix_mode_label, "NORMAL", "control-a should leave select mode after a successful increment")

      helix.decrement()
      assert_equal(current_lines(), { "99", "0x0ff", "0b0011", "1_999" }, "control-x should decrement the current integer selections")
      assert_equal(selection_texts(), { "99", "0x0ff", "0b0011", "1_999" }, "control-x should keep selections on the decremented values")
      assert_equal(vim.g.helix_mode_label, "NORMAL", "control-x should stay in normal mode after decrementing")
    end,
  },
  {
    name = "increment with hash register offsets each selection",
    run = function()
      reset_case({ "9 skip 1" }, 1, 0)
      local namespace = vim.api.nvim_create_namespace("test-increment-unchanged-selection")
      local mark = vim.api.nvim_buf_set_extmark(0, namespace, 0, 3, {})
      helix.select_whole_buffer()
      helix.select_regex_matches("9|skip|1")
      helix.select_register("#")

      helix.increment()
      assert_equal(current_lines(), { "10 skip 4" }, "quote-hash control-a should count the skipped selection in the increment amount")
      assert_equal(selection_texts(), { "10", "skip", "4" }, "quote-hash control-a should track both changed and unchanged ranges")
      assert_equal(vim.api.nvim_buf_get_extmark_by_id(0, namespace, mark, {}), { 0, 4 }, "the mark inside unchanged text should only shift with the preceding edit")
    end,
  },
  {
    name = "hash paste uses buffer order instead of primary order",
    run = function()
      reset_case({ "x", "x", "x" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("x")
      helix.rotate_selections("forward")

      helix.paste_before("#")
      assert_equal(current_lines(), { "1x", "2x", "3x" }, "quote-hash paste should insert selection indices in buffer order even when the primary selection moved")
    end,
  },
  {
    name = "async range formatting preserves selection and discards stale replies",
    run = function()
      reset_case({ "alpha", "😀beta" }, 1, 0)
      helix.select_whole_buffer()

      local original_get_clients = vim.lsp.get_clients
      local requests, cancelled = {}, {}
      local client = { name = "fake", offset_encoding = "utf-16" }
      function client:request(method, params, callback)
        assert_equal(method, "textDocument/rangeFormatting", "equal should request range formatting")
        requests[#requests + 1] = { params = params, reply = callback }
        return true, #requests
      end
      function client:cancel_request(id)
        cancelled[id] = true
      end
      vim.lsp.get_clients = function(opts)
        if opts and opts.method == "textDocument/rangeFormatting" then
          return { client }
        end
        return {}
      end

      local edits = {
        { range = { start = { line = 0, character = 0 }, ["end"] = { line = 0, character = 0 } }, newText = "  " },
        { range = { start = { line = 1, character = 0 }, ["end"] = { line = 1, character = 0 } }, newText = "  " },
      }

      local ok, err = xpcall(function()
        helix.format_selections()
        assert_equal(current_lines(), { "alpha", "😀beta" }, "equal should return while the server is pending")
        assert_equal(requests[1].params.range, {
          start = { line = 0, character = 0 },
          ["end"] = { line = 1, character = 6 },
        }, "the LSP range should use the client's character encoding")

        helix.format_selections()
        assert(vim.wait(200, function() return cancelled[1] end), "a newer request should cancel the older one")
        requests[1].reply(nil, edits)
        vim.wait(10)
        assert_equal(current_lines(), { "alpha", "😀beta" }, "a cancelled reply should leave the buffer alone")
        requests[2].reply(nil, edits)
        assert(vim.wait(200, function() return current_lines()[1] == "  alpha" end), "format edits should arrive")
        assert_equal(current_lines(), { "  alpha", "  😀beta" }, "equal should apply the formatter edits")
        assert_equal(selection_texts(), { "alpha\n  😀beta" }, "equal should preserve the formatted selection")

        helix.undo()
        assert_equal(current_lines(), { "alpha", "😀beta" }, "one undo should revert the formatting")
        assert_equal(selection_texts(), { "alpha\n😀beta" }, "undo should restore the original selection")

        helix.format_selections()
        vim.api.nvim_buf_set_text(0, 0, 0, 0, 0, "typed ")
        requests[3].reply(nil, edits)
        vim.wait(10)
        assert_equal(current_lines(), { "typed alpha", "😀beta" }, "an edit should invalidate the outstanding formatting")

        helix.format_selections()
        vim.api.nvim_win_set_cursor(0, { 2, 4 })
        requests[4].reply(nil, edits)
        vim.wait(10)
        assert_equal(current_lines(), { "typed alpha", "😀beta" }, "moving the cursor should invalidate the outstanding formatting")

        helix.format_selections()
        vim.api.nvim_buf_set_text(0, 0, 0, 0, 0, "again ")
        assert(vim.wait(1500, function() return cancelled[5] end), "the request timeout should cancel formatting")
        requests[5].reply(nil, edits)
        vim.wait(10)
        assert_equal(current_lines(), { "again typed alpha", "😀beta" }, "a timed-out reply should leave the buffer alone")
      end, debug.traceback)
      vim.lsp.get_clients = original_get_clients
      if not ok then
        error(err)
      end
    end,
  },
  {
    name = "paste after in select mode preserves selections and exits to normal mode",
    run = function()
      reset_case({ "." }, 1, 0)
      helix.select_whole_buffer()
      helix.yank_selection("a")

      reset_case({ "aa aa" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("aa")
      helix.toggle_select_mode()

      helix.paste_after("a")

      assert_equal(current_lines(), { "aa. aa." }, "p in select mode should insert after each selection without selecting the inserted text")
      assert_equal(selection_texts(), { "aa", "aa" }, "p in select mode should keep the original selections")
      assert_equal(vim.g.helix_mode_label, "NORMAL", "p in select mode should leave select mode")
    end,
  },
  {
    name = "paste before in select mode preserves selections and exits to normal mode",
    run = function()
      reset_case({ "." }, 1, 0)
      helix.select_whole_buffer()
      helix.yank_selection("b")

      reset_case({ "aa aa" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("aa")
      helix.toggle_select_mode()

      helix.paste_before("b")

      assert_equal(current_lines(), { ".aa .aa" }, "P in select mode should insert before each selection without selecting the inserted text")
      assert_equal(selection_texts(), { "aa", "aa" }, "P in select mode should keep the original selections")
      assert_equal(vim.g.helix_mode_label, "NORMAL", "P in select mode should leave select mode")
    end,
  },
  {
    name = "R replaces current grapheme at lone cursor",
    run = function()
      reset_case({ "a" }, 1, 0)
      helix.select_whole_buffer()
      helix.yank_selection('"')

      reset_case({ "xbc" }, 1, 0)
      helix.replace_selection_with_yank('"')
      assert_equal(current_lines(), { "abc" }, "R should replace the current grapheme under a lone cursor")
      assert_equal(selection_texts(), { "a" }, "R should leave the replaced text selected")
    end,
  },
  {
    name = "linewise paste after deletes inserts below current line",
    run = function()
      reset_case({ "alpha", "beta", "gamma", "tail" }, 2, 0)

      helix.extend_line()
      helix.delete("a")
      assert_equal(current_lines(), { "alpha", "gamma", "tail" }, "x d should delete the selected whole line")

      helix.paste_after("a")
      assert_equal(current_lines(), { "alpha", "gamma", "beta", "tail" }, "p should paste a deleted whole line below the current line")
      assert_equal(selection_texts(), { "beta\n" }, "p should leave the pasted line selected")
    end,
  },
  {
    name = "linewise paste after an unterminated last line inserts at EOF",
    run = function()
      reset_case({ "alpha", "beta" }, 1, 0)
      helix.extend_line()
      helix.yank_selection("a")

      reset_case({ "alpha", "beta" }, 2, 0)
      helix.paste_after("a")
      assert_equal(current_lines(), { "alpha", "betaalpha" }, "p should append the yank at the end of the last line")
      assert_equal(selection_texts(), { "alpha\n" }, "p should select the inserted text and its newline")
      helix.undo()
      assert_equal(current_lines(), { "alpha", "beta" }, "undo should restore the original lines")
      assert_equal(position.has_final_newline(0), false, "undo should restore the missing final newline")
      helix.redo()
      assert_equal(selection_texts(), { "alpha\n" }, "redo should restore the selected suffix")
    end,
  },
  {
    name = "linewise paste selects each inserted block across shared and distinct rows",
    run = function()
      local original = { "yank é", "TAG a TAG", "TAG z", "tail" }
      reset_case(original, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("yank é\\n")
      helix.yank_selection("a")
      helix.select_whole_buffer()
      helix.select_regex_matches("TAG")
      helix.rotate_selections("forward")

      feed('"a2p')
      local block = "yank é\nyank é\n"
      assert_equal(selection_texts(), { block, block, block }, "each paste should select its own two inserted lines")
      assert_equal(all_cursor_positions(), { { 4, 8 }, { 6, 8 }, { 9, 8 } }, "ranges should account for earlier inserts")
      assert_equal(helix.current_selection().primary_index, 2, "the selected primary should follow its own paste")
      helix.undo()
      assert_equal(current_lines(), original, "one undo should remove all of the inserted lines")
      assert_equal(selection_texts(), { "TAG", "TAG", "TAG" }, "undo should restore the original targets")
      helix.redo()
      assert_equal(selection_texts(), { block, block, block }, "redo should restore every pasted block")
    end,
  },
  {
    name = "linewise paste preserves a trailing blank row",
    run = function()
      reset_case({ "α", "", "tail" }, 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("α\\n\\n")
      helix.yank_selection("a")

      reset_case({ "target" }, 1, 0)
      helix.paste_after("a")
      assert_equal(current_lines(), { "targetα", "" }, "linewise paste should preserve the blank row before EOF")
      assert_equal(selection_texts(), { "α\n\n" }, "p should select both pasted line breaks")
      helix.undo()
      assert_equal(current_lines(), { "target" }, "one undo should revert both pasted rows")
    end,
  },
  {
    name = "leader R replaces current grapheme from clipboard at lone cursor",
    run = function()
      reset_case({ "a" }, 1, 0)
      helix.select_whole_buffer()
      helix.yank_selection("+")

      reset_case({ "ybc" }, 1, 0)
      helix.replace_selection_with_yank("+")
      assert_equal(current_lines(), { "abc" }, "leader R should replace the current grapheme from the clipboard register")
      assert_equal(selection_texts(), { "a" }, "leader R should leave the replaced text selected")
    end,
  },
  {
    name = "gf auto-detects quoted relative paths at a lone cursor",
    run = function()
      local dir = vim.fn.tempname()
      local main = dir .. "/main.txt"
      local child = dir .. "/README.md"

      vim.fn.mkdir(dir, "p")
      vim.fn.writefile({ 'see "README.md" here' }, main)
      vim.fn.writefile({ "child" }, child)
      vim.cmd.edit(vim.fn.fnameescape(main))
      vim.api.nvim_win_set_cursor(0, { 1, 4 })
      local jump_count = #jumplist_items()

      local ok, err = pcall(helix.goto_file_targets)
      assert_equal(ok, true, "gf should not error at a lone cursor on a quoted path: " .. tostring(err))
      assert_equal(vim.fs.normalize(vim.api.nvim_buf_get_name(0)), vim.fs.normalize(child), "gf should open the detected relative path near the cursor")
      assert_equal(#jumplist_items(), jump_count + 1, "gf should save its source selection to the jumplist")
    end,
  },
  {
    name = "gf auto-detects quoted relative paths from the closing quote",
    run = function()
      local dir = vim.fn.tempname()
      local main = dir .. "/main.txt"
      local child = dir .. "/README.md"

      vim.fn.mkdir(dir, "p")
      vim.fn.writefile({ 'see "README.md" here' }, main)
      vim.fn.writefile({ "child" }, child)
      vim.cmd.edit(vim.fn.fnameescape(main))
      vim.api.nvim_win_set_cursor(0, { 1, 14 })

      local ok, err = pcall(helix.goto_file_targets)
      assert_equal(ok, true, "gf should not error at a lone cursor on the closing quote: " .. tostring(err))
      assert_equal(vim.fs.normalize(vim.api.nvim_buf_get_name(0)), vim.fs.normalize(child), "gf should open the detected relative path from the closing quote too")
    end,
  },
  {
    name = "gf auto-detects whole filename-like token at a lone cursor",
    run = function()
      local dir = vim.fn.tempname()
      local main = dir .. "/main.txt"
      local child = dir .. "/intended,"

      vim.fn.mkdir(dir, "p")
      vim.fn.writefile({ "move intended, later" }, main)
      vim.cmd.edit(vim.fn.fnameescape(main))
      vim.api.nvim_win_set_cursor(0, { 1, 7 })

      local ok, err = pcall(helix.goto_file_targets)
      assert_equal(ok, true, "gf should not error at a lone cursor on a filename-like token: " .. tostring(err))
      assert_equal(vim.fs.normalize(vim.api.nvim_buf_get_name(0)), vim.fs.normalize(child), "gf should open the whole filename-like token near the cursor, not just one character")
    end,
  },
  {
    name = "gf auto-detects whole filename-like token from a single-cell selection",
    run = function()
      local dir = vim.fn.tempname()
      local main = dir .. "/main.txt"
      local child = dir .. "/intended,"

      vim.fn.mkdir(dir, "p")
      vim.fn.writefile({ "move intended, later" }, main)
      vim.cmd.edit(vim.fn.fnameescape(main))
      vim.api.nvim_win_set_cursor(0, { 1, 7 })
      helix.toggle_select_mode()

      local ok, err = pcall(helix.goto_file_targets)
      assert_equal(ok, true, "gf should not error from a single-cell selection inside a filename-like token: " .. tostring(err))
      assert_equal(vim.fs.normalize(vim.api.nvim_buf_get_name(0)), vim.fs.normalize(child), "gf should auto-detect the whole token from a single-cell selection, not open the selected character")
    end,
  },
  {
    name = "gf resolves nested paths with braced variables",
    run = function()
      local dir = vim.fn.tempname()
      local files = vim.fs.joinpath(dir, "docs", "subdir")
      local child = vim.fs.joinpath(files, "%résumé.txt")
      vim.fn.mkdir(files, "p")
      vim.fn.writefile({ "child" }, child)
      local source = vim.fs.joinpath(dir, "index.txt")
      vim.fn.writefile({ 'see "${HELIX_TEST_TARGET}/subdir/%résumé.txt"' }, source)
      vim.cmd.edit(vim.fn.fnameescape(source))
      vim.api.nvim_win_set_cursor(0, { 1, 4 })
      local jumps = #jumplist_items()

      local old_dir = vim.env.HELIX_TEST_TARGET
      vim.env.HELIX_TEST_TARGET = "docs"
      local ok, err = pcall(helix.goto_file_targets)
      vim.env.HELIX_TEST_TARGET = old_dir
      assert_equal(ok, true, "gf should accept a braced path variable: " .. tostring(err))
      assert_equal(vim.api.nvim_buf_get_name(0), child, "gf should open the complete filename relative to the source")
      assert_equal(#jumplist_items(), jumps + 1, "opening a nested file should save one jump")
    end,
  },
  {
    name = "gf trims explicit selections before opening files",
    run = function()
      local dir = vim.fn.tempname()
      local main = dir .. "/main.txt"
      local child = dir .. "/notes.md"

      vim.fn.mkdir(dir, "p")
      vim.fn.writefile({ "notes.md" }, child)
      vim.fn.writefile({ "  notes.md  " }, main)
      vim.cmd.edit(vim.fn.fnameescape(main))

      helix.select_whole_buffer()
      helix.goto_file_targets()

      assert_equal(vim.fs.normalize(vim.api.nvim_buf_get_name(0)), vim.fs.normalize(child), "gf should trim selected paths before opening them")
    end,
  },
  {
    name = "gf opens URLs without adding an editor jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "https://example.com/path" }, 1, 0)
        helix.select_whole_buffer()
        local original_open = vim.ui.open
        local opened
        vim.ui.open = function(target)
          opened = target
        end
        local ok, err = xpcall(helix.goto_file_targets, debug.traceback)
        vim.ui.open = original_open
        if not ok then
          error(err)
        end
        assert_equal(opened, "https://example.com/path", "gf should delegate URLs to the system opener")
        assert_equal(#jumplist_items(), 0, "opening a URL should not create an editor jump")
      end)
    end,
  },
}

local jumplist_cases = {
  {
    name = "file buffer search and change pickers checkpoint on selection",
    run = function()
      local cases = {
        { builtin = "find_files", picker = "find_files_in_cwd", reason = "file-picker" },
        { builtin = "buffers", picker = "buffer_picker", reason = "buffer-picker" },
        { builtin = "live_grep", picker = "live_grep_in_git_root", reason = "global-search" },
        { builtin = "git_status", picker = "changed_file_picker", reason = "changed-file-picker" },
      }

      for _, case in ipairs(cases) do
        with_fresh_jumplist_tab(function()
          reset_case({ "origin" }, 1, 0)
          local before = jumplist_items()
          with_stubbed_telescope_builtin(case.builtin, function(get_picker_opts)
            pickers[case.picker]()
            local picker_opts = get_picker_opts()
            assert(picker_opts and picker_opts.attach_mappings, case.picker .. " should install picker mappings")
            picker_opts.attach_mappings(0, function() end)
            local action = require("telescope.actions").select_default
            local pre = action._pre[action[1]]
            local post = action._post[action[1]]
            assert(pre or post, case.picker .. " should checkpoint its source on selection")
            if pre then
              pre()
            end
            if post then
              post()
            end
          end)
          local after = jumplist_items()
          assert_equal(#after, #before + 1, case.picker .. " should add a jumplist entry")
          assert_equal(after[1].reason, case.reason, case.picker .. " should use the expected reason")
        end)
      end
    end,
  },
  {
    name = "resumed pickers receive a fresh jumplist checkpoint",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "first", "second" }, 1, 0)
        with_stubbed_telescope_builtin("resume", function(get_picker_opts)
          pickers.resume_last_picker()
          local first_opts = get_picker_opts()
          first_opts.attach_mappings(0, function() end)
          local action = require("telescope.actions").select_default
          action._pre[action[1]]()
        end)
        assert_equal(jumplist_items()[1].reason, "picker-resume", "first resume should save a fresh source")

        vim.api.nvim_win_set_cursor(0, { 2, 0 })
        with_stubbed_telescope_builtin("resume", function(get_picker_opts)
          pickers.resume_last_picker()
          local second_opts = get_picker_opts()
          second_opts.attach_mappings(0, function() end)
          local action = require("telescope.actions").select_default
          action._pre[action[1]]()
        end)
        assert_equal(#jumplist_items(), 2, "a second resume should not reuse the first idempotent closure")
      end)
    end,
  },
  {
    name = "symbol and diagnostic pickers record a jump only on selection",
    run = function()
      local cases = {
        { builtin = "lsp_document_symbols", picker = "document_symbols_picker", reason = "symbol" },
        {
          builtin = "lsp_dynamic_workspace_symbols",
          picker = "workspace_symbols_picker",
          reason = "workspace-symbol",
        },
        { builtin = "diagnostics", picker = "diagnostics_picker", reason = "diagnostic-picker" },
        {
          builtin = "diagnostics",
          picker = "workspace_diagnostics_picker",
          reason = "workspace-diagnostic-picker",
        },
      }

      for _, case in ipairs(cases) do
        with_fresh_jumplist_tab(function()
          reset_case({ "origin", "destination" }, 1, 0)
          local before = jumplist_items()

          with_stubbed_telescope_builtin(case.builtin, function(get_picker_opts)
            pickers[case.picker]()
            assert_equal(#jumplist_items(), #before, case.picker .. " should not save before picker selection")

            local picker_opts = get_picker_opts()
            assert(picker_opts and picker_opts.attach_mappings, case.picker .. " should install picker mappings")
            picker_opts.attach_mappings(0, function() end)
            assert_equal(#jumplist_items(), #before, case.picker .. " should not save while opening picker mappings")

            local action = require("telescope.actions").select_default
            local commit_jump = action._post[action[1]]
            assert(commit_jump, case.picker .. " should checkpoint the destination view after selection")
            commit_jump()
          end)

          local after = jumplist_items()
          assert_equal(#after, #before + 1, case.picker .. " should add one jumplist entry")
          assert_equal(after[1].reason, case.reason, case.picker .. " should record the expected jumplist reason")
        end)
      end
    end,
  },
  {
    name = "range picker split and tab actions checkpoint the destination view",
    run = function()
      local action_cases = {
        { name = "horizontal", action = "select_horizontal", command = "split" },
        { name = "vertical", action = "select_vertical", command = "vsplit" },
        { name = "tab", action = "select_tab", command = "tab split" },
      }

      for _, case in ipairs(action_cases) do
        with_fresh_jumplist_tab(function()
          reset_case({ "origin", "target" }, 1, 0)
          local source_win = vim.api.nvim_get_current_win()
          local source_tab = vim.api.nvim_get_current_tabpage()
          with_stubbed_telescope_builtin("lsp_document_symbols", function(get_picker_opts)
            pickers.document_symbols_picker()
            get_picker_opts().attach_mappings(0, function() end)
            local action = require("telescope.actions")[case.action]
            local action_state = require("telescope.actions.state")
            local original_selected = action_state.get_selected_entry
            action_state.get_selected_entry = function()
              return {
                value = {
                  bufnr = vim.api.nvim_get_current_buf(),
                  lnum = 2,
                  col = 1,
                  end_lnum = 2,
                  end_col = 7,
                },
              }
            end
            local capture_target = action._pre[action[1]]
            local commit_jump = action._post[action[1]]
            assert(capture_target, case.name .. " range selection should capture the selected destination")
            assert(commit_jump, case.name .. " range selection should install a destination-view checkpoint")

            capture_target()
            vim.cmd(case.command)
            local target_win = vim.api.nvim_get_current_win()
            local target_tab = vim.api.nvim_get_current_tabpage()
            commit_jump()
            action_state.get_selected_entry = original_selected
            assert_equal(#jumplist_items(), 1, case.name .. " destination should receive the source checkpoint")
            assert_equal(selection_texts(), { "target" }, case.name .. " destination should restore the selected range")

            vim.api.nvim_set_current_win(source_win)
            assert_equal(#jumplist_items(), 0, "the original view should not receive the " .. case.name .. " checkpoint")
            if target_tab ~= source_tab then
              vim.api.nvim_set_current_tabpage(target_tab)
              vim.cmd("tabclose!")
              vim.api.nvim_set_current_win(source_win)
            else
              vim.api.nvim_win_close(target_win, true)
            end
          end)
        end)
      end
    end,
  },
  {
    name = "LSP location motions record a jumplist entry only when they jump",
    run = function()
      local cases = {
        { method = "definition", picker = "definitions_picker", reason = "lsp-definition" },
        { method = "declaration", picker = "declarations_picker", reason = "lsp-declaration" },
        { method = "type_definition", picker = "type_definitions_picker", reason = "lsp-type-definition" },
        { method = "references", picker = "references_picker", reason = "lsp-reference" },
        { method = "implementation", picker = "implementations_picker", reason = "lsp-implementation" },
      }

      for _, case in ipairs(cases) do
        with_fresh_jumplist_tab(function()
          reset_case({ "origin", "destination" }, 1, 0)
          local buffer = vim.api.nvim_get_current_buf()
          local before = jumplist_items()

          with_stubbed_lsp_location_request(case.method, function(get_request_opts)
            pickers[case.picker]()
            assert_equal(#jumplist_items(), #before, case.picker .. " should not save before a destination exists")

            local request_opts = get_request_opts()
            assert(request_opts and request_opts.on_list, case.picker .. " should install an LSP location callback")
            request_opts.on_list({
              title = "LSP locations",
              items = {
                {
                  bufnr = buffer,
                  filename = vim.api.nvim_buf_get_name(buffer),
                  lnum = 2,
                  col = 1,
                  end_lnum = 2,
                  end_col = 12,
                  text = "destination",
                },
              },
            })
          end)

          local after = jumplist_items()
          assert_equal(#after, #before + 1, case.picker .. " should add one jumplist entry")
          assert_equal(after[1].reason, case.reason, case.picker .. " should record the expected jumplist reason")
          assert_equal(vim.api.nvim_win_get_cursor(0), { 2, 0 }, case.picker .. " should jump to the LSP location")
          assert_equal(selection_texts(), { "destination" }, case.picker .. " should select the complete LSP range")
          helix.jump_backward()
          assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 0 }, case.picker .. " should jump back to the LSP origin")
          helix.jump_forward()
          assert_equal(vim.api.nvim_win_get_cursor(0), { 2, 0 }, case.picker .. " should jump forward to the LSP destination")
        end)
      end
    end,
  },
  {
    name = "LSP jumps into a reused window keep their jumplist reachable",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "origin" }, 1, 0)
        local origin_buffer = vim.api.nvim_get_current_buf()
        local origin_win = vim.api.nvim_get_current_win()

        vim.cmd("vnew")
        local target_buffer = vim.api.nvim_get_current_buf()
        local target_win = vim.api.nvim_get_current_win()
        vim.api.nvim_buf_set_lines(target_buffer, 0, -1, false, { "destination" })
        vim.api.nvim_set_current_win(origin_win)

        with_stubbed_lsp_location_request("definition", function(get_request_opts)
          pickers.definitions_picker()
          get_request_opts().on_list({
            title = "LSP locations",
            items = {
              {
                bufnr = target_buffer,
                filename = vim.api.nvim_buf_get_name(target_buffer),
                lnum = 1,
                col = 1,
                text = "destination",
              },
            },
          })
        end)

        assert_equal(vim.api.nvim_get_current_win(), target_win, "definition should reuse the window displaying its target")
        helix.jump_backward()
        assert_equal(vim.api.nvim_get_current_buf(), origin_buffer, "jump backward should restore the origin in the reused window")
        helix.jump_forward()
        assert_equal(vim.api.nvim_get_current_buf(), target_buffer, "jump forward should restore the LSP target in the reused window")
      end)
    end,
  },
  {
    name = "Lean infoview location jumps checkpoint the source view",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "origin", "destination" }, 1, 0)
        local before = #jumplist_items()

        vim.api.nvim_exec_autocmds("User", {
          pattern = "LeanInfoviewGoTo",
          data = { kind = "definition" },
        })

        local after = jumplist_items()
        assert_equal(#after, before + 1, "a resolved infoview gd should add one jumplist entry")
        assert_equal(after[1].reason, "lsp-definition", "infoview gd should record an LSP definition jump")

        vim.api.nvim_win_set_cursor(0, { 2, 0 })
        helix.jump_backward()
        assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 0 }, "C-o should return to the pre-jump Lean source")
        helix.jump_forward()
        assert_equal(vim.api.nvim_win_get_cursor(0), { 2, 0 }, "C-i should return to the infoview destination")
      end)
    end,
  },
  {
    name = "save selection records a manual jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "alpha beta" }, 1, 0)
        assert_jumplist_push("manual", "save_selection_to_jumplist", function()
          helix.save_selection_to_jumplist()
        end)
      end)
    end,
  },
  {
    name = "search forward records a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "alpha beta alpha" }, 1, 0)
        assert_jumplist_push("search", "search_regex", function()
          helix.search_regex()
          feed_deferred("beta<CR>")
        end)
      end)
    end,
  },
  {
    name = "search backward records a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "alpha beta alpha" }, 1, 15)
        assert_jumplist_push("search", "search_regex_backward", function()
          helix.search_regex_backward()
          feed_deferred("beta<CR>")
        end)
      end)
    end,
  },
  {
    name = "search next does not record a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "alpha beta alpha beta" }, 1, 0)
        helix.search_regex()
        feed_deferred("beta<CR>")
        assert_no_jumplist_push("search_next", function()
          helix.search_next("forward")
        end)
      end)
    end,
  },
  {
    name = "flash jump records a jumplist entry and can be traversed in both directions",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "alpha beta gamma" }, 1, 0)
        with_stubbed_getcharstr({ "b", "a" }, function()
          assert_jumplist_push("flash-jump", "flash_jump", helix.flash_jump)
        end)
        assert_equal(jumplist_items()[1].cursor_pos, { 1, 1 }, "the jump should save the original cursor")
        helix.jump_backward()
        assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 0 }, "Ctrl-o should restore the origin")
        helix.jump_forward()
        assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 6 }, "Ctrl-i should restore the destination")
      end)
    end,
  },
  {
    name = "flash treesitter does not record a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "return foo(bar)" }, 1, 11)
        start_treesitter("lua")
        with_stubbed_getcharstr("a", function()
          assert_no_jumplist_push("flash_treesitter", function()
            helix.flash_treesitter()
          end)
        end)
      end)
    end,
  },
  {
    name = "goto last line records a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "one", "two", "three" }, 1, 0)
        assert_jumplist_push("goto-last-line", "goto_last_line", function()
          helix.goto_last_line()
        end)
      end)
    end,
  },
  {
    name = "goto line records a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "one", "two", "three" }, 1, 0)
        assert_jumplist_push("goto-line", "goto_line", function()
          feed("2G")
        end)
      end)
    end,
  },
  {
    name = "goto line without a count is a no-op",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "one", "two", "three" }, 1, 0)
        assert_no_jumplist_push("goto_line without count", function()
          helix.goto_line()
        end)
        assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 0 }, "G without a count should not move")
      end)
    end,
  },
  {
    name = "goto file start records a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "one", "two", "three" }, 3, 0)
        assert_jumplist_push("goto-file-start", "goto_file_start", function()
          helix.goto_file_start()
        end)
      end)
    end,
  },
  {
    name = "goto file start records selections in select mode",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "one", "two", "three" }, 1, 0)
        helix.select_regex_matches("one|three")
        helix.toggle_select_mode()
        assert_jumplist_push("goto-file-start", "goto_file_start select mode", function()
          helix.goto_file_start()
        end)
      end)
    end,
  },
  {
    name = "goto column records a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "abcdef" }, 1, 5)
        assert_jumplist_push("goto-column", "goto_column", function()
          helix.goto_column()
        end)
      end)
    end,
  },
  {
    name = "goto column counts graphemes and reaches a short line's newline",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "\t界é👩‍💻x", "a", "tail" }, 1, 0)
        feed("3g|")
        assert_equal(helix.primary_range():text(), "é", "3g| should count the tab and wide grapheme once each")
        feed("v5g|")
        assert_equal(selection_texts(), { "é👩‍💻x" }, "g| should extend from the original anchor in select mode")

        reset_case({ "a", "tail" }, 1, 0)
        feed("99g|")
        assert_equal(helix.primary_range():text(), "\n", "a count past the line should reach the newline cell")
        feed("h")
      end)
    end,
  },
  {
    name = "motions and edits keep NUL cells in the buffer",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "a\0é界", "a\0z" }, 1, 0)
        feed("2g|C")
        assert_equal(helix.current_selection():texts(), { "\0", "\0" }, "a vertical clone should land on both NUL cells")

        feed("rX")
        assert_equal(current_lines(), { "aXé界", "aXz" }, "replacing both NULs should preserve the adjacent graphemes")
        feed("u")
        assert_equal(current_lines(), { "a\0é界", "a\0z" }, "undo should restore the NUL bytes")

        feed("%~")
        assert_equal(current_lines(), { "A\0É界", "A\0Z" }, "case toggles should process text on both sides of NUL")
        feed("u")
        assert_equal(current_lines(), { "a\0é界", "a\0z" }, "case undo should restore the complete buffer")
      end)
    end,
  },
  {
    name = "goto last accessed file records a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "alpha" }, 1, 0)
        vim.cmd("enew!")
        vim.api.nvim_buf_set_lines(0, 0, -1, false, { "beta" })
        vim.api.nvim_win_set_cursor(0, { 1, 0 })
        assert_jumplist_push("last-accessed-file", "goto_last_accessed_file", function()
          helix.goto_last_accessed_file()
        end)
      end)
    end,
  },
  {
    name = "goto last modified file records a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "alpha" }, 1, 0)
        feed("A!<Esc>")
        vim.cmd("enew!")
        vim.api.nvim_buf_set_lines(0, 0, -1, false, { "beta" })
        vim.api.nvim_win_set_cursor(0, { 1, 0 })
        assert_jumplist_push("last-modified-file", "goto_last_modified_file", function()
          helix.goto_last_modified_file()
        end)
      end)
    end,
  },
  {
    name = "goto last modified file can switch in both directions",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "first" }, 1, 0)
        local first = vim.api.nvim_get_current_buf()
        local second = vim.api.nvim_create_buf(true, false)
        vim.api.nvim_set_current_buf(second)
        vim.api.nvim_buf_set_lines(second, 0, -1, false, { "second" })

        feed("gm")
        assert_equal(vim.api.nvim_get_current_buf(), first, "skip the current buffer without skipping its successor")
        feed("gm")
        assert_equal(vim.api.nvim_get_current_buf(), second, "keep both modified buffers in history")
      end)
    end,
  },
  {
    name = "last modified buffers belong to the window that left them",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "first 界" }, 1, 0)
        local first = vim.api.nvim_get_current_buf()
        local second = vim.api.nvim_create_buf(true, false)
        vim.api.nvim_set_current_buf(second)
        local source = vim.api.nvim_get_current_win()
        helix.split_current_view("vertical")
        local clone = vim.api.nvim_get_current_win()

        local third = vim.api.nvim_create_buf(true, false)
        vim.api.nvim_set_current_buf(third)
        vim.api.nvim_buf_set_lines(third, 0, -1, false, { "third é" })
        vim.api.nvim_set_current_buf(second)

        vim.api.nvim_set_current_win(source)
        feed("gm")
        assert_equal(vim.api.nvim_get_current_buf(), first, "the source view should use its own history")
        vim.api.nvim_set_current_win(clone)
        feed("gm")
        assert_equal(vim.api.nvim_get_current_buf(), third, "the cloned view should keep its newer edit")
      end)
    end,
  },
  {
    name = "goto last modification records a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "alpha", "beta" }, 1, 0)
        feed("A!<Esc>")
        vim.api.nvim_win_set_cursor(0, { 2, 0 })
        assert_jumplist_push("last-modification", "goto_last_modification", function()
          helix.goto_last_modification()
        end)
      end)
    end,
  },
  {
    name = "goto diagnostic records a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "alpha", "oops", "beta" }, 1, 0)
        local ns = vim.api.nvim_create_namespace("motion-test-jumplist-diagnostic")
        vim.diagnostic.set(ns, 0, {
          {
            lnum = 1,
            col = 0,
            end_lnum = 1,
            end_col = 4,
            message = "oops",
            severity = vim.diagnostic.severity.ERROR,
          },
        })
        assert_jumplist_push("diagnostic", "goto_diagnostic", function()
          helix.goto_diagnostic("forward")
        end)
      end)
    end,
  },
  {
    name = "goto edge diagnostic records a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "alpha", "oops", "beta", "warn" }, 2, 0)
        local ns = vim.api.nvim_create_namespace("motion-test-jumplist-edge-diagnostic")
        vim.diagnostic.set(ns, 0, {
          {
            lnum = 1,
            col = 0,
            end_lnum = 1,
            end_col = 4,
            message = "oops",
            severity = vim.diagnostic.severity.ERROR,
          },
          {
            lnum = 3,
            col = 0,
            end_lnum = 3,
            end_col = 4,
            message = "warn",
            severity = vim.diagnostic.severity.WARN,
          },
        })
        assert_jumplist_push("diagnostic-edge", "goto_edge_diagnostic", function()
          helix.goto_edge_diagnostic("last")
        end)
        assert_equal(selection_texts(), { "warn" }, "]D should select the complete diagnostic range")
      end)
    end,
  },
  {
    name = "goto change records a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "one", "two", "three", "four" }, 1, 0)
        with_stubbed_hunks({ { added = { start = 2, count = 2 } } }, function()
          assert_jumplist_push("change", "goto_change", function()
            helix.goto_change("next")
          end)
        end)
      end)
    end,
  },
  {
    name = "goto textobject records a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({
          "",
          "ChangeResult Executable::setToLive() {",
          "  if (live)",
          "    return ChangeResult::NoChange;",
          "  live = true;",
          "  return ChangeResult::Change;",
          "}",
        }, 1, 0)
        start_treesitter("cpp")
        assert_jumplist_push("textobject", "goto_textobject", function()
          helix.goto_textobject("function", "forward")
        end)
      end)
    end,
  },
  {
    name = "goto treesitter sibling records a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "return foo, bar, baz" }, 1, 8)
        start_treesitter("lua")
        assert_jumplist_push("treesitter-sibling", "goto_treesitter_sibling", function()
          helix.goto_treesitter_sibling("forward")
        end)
      end)
    end,
  },
  {
    name = "goto treesitter sibling edge records a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "return foo, bar, baz" }, 1, 12)
        start_treesitter("lua")
        assert_jumplist_push("treesitter-sibling-edge", "goto_treesitter_sibling_edge", function()
          helix.goto_treesitter_sibling_edge("last")
        end)
      end)
    end,
  },
  {
    name = "goto treesitter child records a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "return foo(bar, baz)" }, 1, 11)
        start_treesitter("lua")
        with_stubbed_getcharstr({ "z", "z" }, function()
          helix.select_around_pair()
          helix.select_around_pair()
        end)
        assert_jumplist_push("treesitter-child", "goto_treesitter_child", function()
          helix.goto_treesitter_child("last")
        end)
      end)
    end,
  },
  {
    name = "goto paragraph records a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "alpha", "beta", "", "gamma" }, 1, 0)
        assert_jumplist_push("paragraph", "goto_paragraph", function()
          helix.goto_paragraph("forward")
        end)
      end)
    end,
  },
  {
    name = "select regex records a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "alpha beta alpha" }, 1, 0)
        helix.select_whole_buffer()
        with_stubbed_input("alpha", function()
          assert_jumplist_push("select-regex", "select_regex_matches", function()
            helix.select_regex_matches()
          end)
        end)
      end)
    end,
  },
  {
    name = "keep selections record a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "alpha beta gamma" }, 1, 0)
        helix.select_whole_buffer()
        helix.select_regex_matches("alpha|beta")
        with_stubbed_input("alpha", function()
          assert_jumplist_push("keep-selections", "filter_selections_by_regex keep", function()
            helix.filter_selections_by_regex(true)
          end)
        end)
      end)
    end,
  },
  {
    name = "remove selections record a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "alpha beta gamma" }, 1, 0)
        helix.select_whole_buffer()
        helix.select_regex_matches("alpha|beta")
        with_stubbed_input("alpha", function()
          assert_jumplist_push("remove-selections", "filter_selections_by_regex remove", function()
            helix.filter_selections_by_regex(false)
          end)
        end)
      end)
    end,
  },
  {
    name = "split selection regex records a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "alpha beta gamma" }, 1, 0)
        helix.select_whole_buffer()
        with_stubbed_input(" ", function()
          assert_jumplist_push("split-selection", "split_selection_by_regex", function()
            helix.split_selection_by_regex()
          end)
        end)
      end)
    end,
  },
  {
    name = "goto match does not record a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "foo(bar)" }, 1, 3)
        assert_no_jumplist_push("goto_match", function()
          helix.goto_match()
        end)
      end)
    end,
  },
  {
    name = "split selection by line does not record a jumplist entry",
    run = function()
      with_fresh_jumplist_tab(function()
        reset_case({ "alpha", "beta", "gamma" }, 1, 0)
        helix.select_whole_buffer()
        assert_no_jumplist_push("split_selection_by_line", function()
          helix.split_selection_by_line()
        end)
      end)
    end,
  },
}

for _, case in ipairs(jumplist_cases) do
  cases[#cases + 1] = case
end

for _, case in ipairs(cases) do
  case.run()
end

print("motion-tests-ok")
