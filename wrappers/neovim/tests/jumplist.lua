local jumplist_module = require("axelcool1234.helix.jumplist")
local state_module = require("axelcool1234.helix.state")
local range_module = require("axelcool1234.helix.range")
local selection_module = require("axelcool1234.helix.selection")

local function assert_equal(actual, expected, label)
  if not vim.deep_equal(actual, expected) then
    error(label .. "\nexpected: " .. vim.inspect(expected) .. "\nactual:   " .. vim.inspect(actual))
  end
end

local function fresh_buffer(lines)
  vim.cmd("enew!")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  return vim.api.nvim_get_current_buf()
end

local function snapshot(buffer, row, entries)
  entries = entries or { range_module.from_span_cells(buffer, { row, 1 }, { row, 1 }) }
  for _, entry in ipairs(entries) do
    entry.goal_display_col = entry.goal_display_col or entry:cursor()[2]
  end
  return {
    buffer = buffer,
    selection = selection_module.new(buffer, entries, 1),
    had_preview = #entries > 1,
  }
end

local function new_jumplist(buffer, opts)
  opts = opts or {}
  local live = snapshot(buffer, 1)
  local restored
  local current_win = opts.current_win or vim.api.nvim_get_current_win
  local jumplist = jumplist_module.new({
    snapshot_limit = opts.snapshot_limit,
    current_win = current_win,
    capture = function()
      return vim.deepcopy(live)
    end,
    restore = function(value)
      restored = vim.deepcopy(value)
    end,
  })
  return jumplist, function(value)
    live = value
  end, function()
    return restored
  end
end

local cases = {
  {
    name = "counted backward and forward jumps count from the live location",
    run = function()
      local buffer = fresh_buffer({ "a", "b", "c" })
      local jumplist, set_live, restored = new_jumplist(buffer)
      jumplist.push_snapshot(snapshot(buffer, 1), "A")
      jumplist.push_snapshot(snapshot(buffer, 2), "B")
      set_live(snapshot(buffer, 3))

      assert_equal(jumplist.jump_backward(2), true, "two backward jumps should succeed")
      assert_equal(restored().cursor_pos, { 1, 1 }, "two backward jumps should reach A")
      assert_equal(jumplist.jump_forward(2), true, "two forward jumps should return to the live location")
      assert_equal(restored().cursor_pos, { 3, 1 }, "two forward jumps should reach C")
    end,
  },
  {
    name = "out of bounds backward jumps do not synthesize a live entry",
    run = function()
      local buffer = fresh_buffer({ "a", "b", "c" })
      local jumplist, set_live = new_jumplist(buffer)
      jumplist.push_snapshot(snapshot(buffer, 1), "A")
      jumplist.push_snapshot(snapshot(buffer, 2), "B")
      set_live(snapshot(buffer, 3))
      assert_equal(jumplist.jump_backward(99), false, "an excessive count should fail")
      assert_equal(#jumplist.items(), 2, "a failed jump should leave the list unchanged")
    end,
  },
  {
    name = "duplicates are removed and a new branch truncates forward history",
    run = function()
      local buffer = fresh_buffer({ "a", "b", "c", "d" })
      local jumplist, set_live = new_jumplist(buffer)
      assert_equal(jumplist.push_snapshot(snapshot(buffer, 1), "A"), true, "first snapshot should be stored")
      assert_equal(jumplist.push_snapshot(snapshot(buffer, 1), "duplicate"), false, "duplicates should be ignored")
      jumplist.push_snapshot(snapshot(buffer, 2), "B")
      set_live(snapshot(buffer, 3))
      jumplist.jump_backward(1)
      jumplist.push_snapshot(snapshot(buffer, 2), "branch")
      assert_equal(jumplist.jump_forward(1), false, "pushing after a backward jump should truncate the old future")
      assert_equal(#jumplist.items(), 2, "the new branch should retain only A and the branch point")
    end,
  },
  {
    name = "snapshot limits prune the oldest entries",
    run = function()
      local buffer = fresh_buffer({ "a", "b", "c" })
      local jumplist = new_jumplist(buffer, { snapshot_limit = 2 })
      jumplist.push_snapshot(snapshot(buffer, 1), "A")
      jumplist.push_snapshot(snapshot(buffer, 2), "B")
      jumplist.push_snapshot(snapshot(buffer, 3), "C")
      local items = jumplist.items()
      assert_equal(#items, 2, "only two snapshots should remain")
      assert_equal({ items[1].reason, items[2].reason }, { "C", "B" }, "the oldest snapshot should be pruned")
    end,
  },
  {
    name = "extmarks track edits and invalid buffers are cleaned",
    run = function()
      local buffer = fresh_buffer({ "a", "b" })
      local jumplist = new_jumplist(buffer)
      jumplist.push_snapshot(snapshot(buffer, 2), "tracked")
      vim.api.nvim_buf_set_lines(buffer, 0, 0, false, { "inserted" })
      assert_equal(jumplist.items()[1].cursor_pos, { 3, 1 }, "a jump should follow an insertion before it")
      vim.api.nvim_buf_delete(buffer, { force = true })
      assert_equal(#jumplist.items(), 0, "entries for invalid buffers should disappear")
    end,
  },
  {
    name = "a deleted saved range selects the next grapheme",
    run = function()
      local buffer = fresh_buffer({ "abc👩‍💻tail", "destination" })
      local jumplist, set_live, restored = new_jumplist(buffer)
      local backward = range_module.from_span_cells(buffer, { 1, 3 }, { 1, 1 })
      jumplist.push_snapshot(snapshot(buffer, 1, { backward }), "before deletion")

      vim.api.nvim_buf_set_text(buffer, 0, 0, 0, 3, { "" })
      set_live(snapshot(buffer, 2))
      assert_equal(jumplist.jump_backward(), true, "the deletion point should still be reachable")
      local range = restored().selection:primary()
      assert_equal(range:text(), "👩‍💻", "the range should cover a complete grapheme at the deletion point")
      assert_equal(range:direction(), 1, "an entirely deleted backward range should collapse to one forward cell")
    end,
  },
  {
    name = "replacing an entire saved range keeps its direction through native undo and redo",
    run = function()
      for _, backward in ipairs({ false, true }) do
        local buffer = fresh_buffer({ "pre TAG tail", "destination" })
        local jumplist, set_live, restored = new_jumplist(buffer)
        local entry = range_module.from_byte_range(buffer, 0, 4, 0, 7, { backward = backward })
        jumplist.push_snapshot(snapshot(buffer, 1, { entry }), "before replacement")
        vim.go.undolevels = vim.go.undolevels

        local function check(text)
          assert_equal(jumplist.jump_to(1), true, "the saved selection should be reachable")
          local selected = restored().selection:primary()
          assert_equal(selected:text(), text, "the jump should cover the replacement")
          assert_equal(selected:direction(), backward and -1 or 1, "the jump should retain its direction")
        end

        vim.api.nvim_buf_set_text(buffer, 0, 4, 0, 7, { "短", "end" })
        set_live(snapshot(buffer, 3))
        check("短\nend")
        vim.cmd.undo()
        check("TAG")
        vim.cmd.redo()

        vim.api.nvim_buf_set_text(buffer, 1, 3, 1, 3, { "!" })
        vim.api.nvim_buf_set_text(buffer, 0, 4, 0, 4, { "!" })
        check("短\nend")
        jumplist.remove_view(vim.api.nvim_get_current_win())
      end
    end,
  },
  {
    name = "a native substitution preserves an exact saved range beside another replacement",
    run = function()
      local buffer = fresh_buffer({ "TAGTAG tail", "destination" })
      local jumplist, set_live, restored = new_jumplist(buffer)
      local first = range_module.from_byte_range(buffer, 0, 0, 0, 3)
      local second = range_module.from_byte_range(buffer, 0, 3, 0, 6, { backward = true })
      jumplist.push_snapshot(snapshot(buffer, 1, { first, second }), "before substitution")
      vim.api.nvim_win_set_cursor(0, { 1, 0 })
      vim.cmd("s/TAG/longer/g")
      set_live(snapshot(buffer, 2))
      assert_equal(jumplist.jump_backward(), true, "the jump should survive the substitution")
      local ranges = restored().selection.ranges
      assert_equal({ ranges[1]:text(), ranges[2]:text() }, { "longer", "longer" }, "the replacement spans should remain separate")
      assert_equal({ ranges[1]:direction(), ranges[2]:direction() }, { 1, -1 }, "both ranges should keep their direction")
      jumplist.remove_view(vim.api.nvim_get_current_win())
    end,
  },
  {
    name = "a missing visual mark removes its jump and adjusts the navigation index",
    run = function()
      local buffer = fresh_buffer({ "alpha", "bravo", "charlie", "delta" })
      local jumplist, set_live, restored = new_jumplist(buffer)
      jumplist.push_snapshot(snapshot(buffer, 1), "A")
      local range = range_module.from_span_cells(buffer, { 2, 1 }, { 2, 3 }, {
        visual_anchor = { 2, 2 },
        visual_cursor = { 2, 4 },
      })
      jumplist.push_snapshot(snapshot(buffer, 2, { range }), "B")
      jumplist.push_snapshot(snapshot(buffer, 3), "C")
      set_live(snapshot(buffer, 4))
      assert_equal(jumplist.jump_backward(), true, "entering the list should land on C")

      local namespace = vim.api.nvim_get_namespaces()["axelcool1234-helix-jumplist"]
      local marks = vim.api.nvim_buf_get_extmarks(buffer, namespace, { 1, 3 }, { 1, 3 }, {})
      assert_equal(#marks, 1, "only B's visual cursor should start at this position")
      assert_equal(vim.api.nvim_buf_del_extmark(buffer, namespace, marks[1][1]), true, "remove the visual cursor")

      local items = jumplist.items()
      assert_equal({ items[1].reason, items[2].reason, items[3].reason }, { "live", "C", "A" }, "discard only B")
      assert_equal(items[2].is_current, true, "C should stay current")
      assert_equal(jumplist.jump_backward(), true, "navigation should skip B")
      assert_equal(restored().cursor_pos, { 1, 1 }, "the next backward jump should land on A")
    end,
  },
  {
    name = "views are isolated and cloning preserves navigation position",
    run = function()
      local buffer = fresh_buffer({ "a", "b", "c" })
      local active_view = 1
      local jumplist, set_live, restored = new_jumplist(buffer, {
        current_win = function()
          return active_view
        end,
      })
      jumplist.push_snapshot(snapshot(buffer, 1), "A")
      jumplist.push_snapshot(snapshot(buffer, 2), "B")
      set_live(snapshot(buffer, 3))
      jumplist.jump_backward(1)
      local namespace = vim.api.nvim_get_namespaces()["axelcool1234-helix-jumplist"]
      local marks = vim.api.nvim_buf_get_extmarks(buffer, namespace, 0, -1, {})
      assert_equal(jumplist.clone_view(1, 2), true, "a populated view should clone")
      assert_equal(vim.api.nvim_buf_get_extmarks(buffer, namespace, 0, -1, {}), marks, "a clone should reuse unchanged marks")

      active_view = 2
      assert_equal(jumplist.jump_backward(1), true, "the clone should preserve the source's current position")
      assert_equal(restored().cursor_pos, { 1, 1 }, "the cloned view should navigate independently to A")
      active_view = 1
      assert_equal(#jumplist.items(), 3, "navigating the clone should not mutate the source view")
      jumplist.push_snapshot(snapshot(buffer, 1), "source branch")
      assert_equal(#jumplist.items(), 1, "the source can truncate its own history")
      jumplist.remove_view(1)
      active_view = 2
      assert_equal(#jumplist.items(), 3, "removing the source should retain the clone's marks")
      assert_equal(jumplist.jump_forward(2), true, "the clone should still be able to return to the live entry")
      assert_equal(restored().cursor_pos, { 3, 1 }, "the clone should still resolve the live entry")
      jumplist.remove_view(2)
      assert_equal(vim.api.nvim_buf_get_extmarks(buffer, namespace, 0, -1, {}), {}, "the last view should release all marks")
    end,
  },
  {
    name = "a split remaps edited jumps before tracking them in the clone",
    run = function()
      local buffer = fresh_buffer({ "abc👩‍💻tail" })
      local jumplist, _, restored = new_jumplist(buffer, { current_win = function() return 2 end })
      local deleted = range_module.from_span_cells(buffer, { 1, 1 }, { 1, 3 })
      jumplist.push_snapshot(snapshot(buffer, 1, { deleted }), "before deletion", 1)
      vim.api.nvim_buf_set_text(buffer, 0, 0, 0, 3, { "" })
      jumplist.clone_view(1, 2)
      vim.api.nvim_buf_set_text(buffer, 0, 0, 0, 0, { "X" })

      assert_equal(jumplist.jump_to(1), true, "the clone should still be able to resolve its jump")
      assert_equal(restored().selection:primary():text(), "👩‍💻", "the clone should track the remapped grapheme after the next edit")
      jumplist.remove_view(1)
      jumplist.remove_view(2)
    end,
  },
  {
    name = "a split remaps jumps when only the logical final newline changes",
    run = function()
      local buffer = fresh_buffer({ "end" })
      vim.bo[buffer].endofline = true
      local jumplist = new_jumplist(buffer)
      local newline = range_module.from_span_cells(buffer, { 1, 4 }, { 1, 4 })
      jumplist.push_snapshot(snapshot(buffer, 1, { newline }), "final newline", 1)
      local tick = vim.api.nvim_buf_get_changedtick(buffer)
      vim.bo[buffer].endofline = false
      assert_equal(vim.api.nvim_buf_get_changedtick(buffer), tick, "the option does not bump changedtick")
      jumplist.clone_view(1, 2)

      local namespace = vim.api.nvim_get_namespaces()["axelcool1234-helix-jumplist"]
      assert_equal(#vim.api.nvim_buf_get_extmarks(buffer, namespace, 0, -1, {}), 2, "the changed EOF should get a fresh mark")
      jumplist.remove_view(1)
      jumplist.remove_view(2)
    end,
  },
}

for _, case in ipairs(cases) do
  local ok, err = xpcall(case.run, debug.traceback)
  if not ok then
    error(case.name .. "\n" .. err)
  end
end

print("jumplist-tests-ok")
