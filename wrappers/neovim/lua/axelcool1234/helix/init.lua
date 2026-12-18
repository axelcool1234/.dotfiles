local state_module = require("axelcool1234.helix.state")
local motion_module = require("axelcool1234.helix.motion")
local find_char = require("axelcool1234.helix.find_char")
local insert_module = require("axelcool1234.helix.insert")
local history_module = require("axelcool1234.helix.history")
local insert_preview = require("axelcool1234.helix.insert_preview")
local jumplist_module = require("axelcool1234.helix.jumplist")
local jump_commands = require("axelcool1234.helix.jump_commands")
local registers_module = require("axelcool1234.helix.registers")
local macro_module = require("axelcool1234.helix.macro")
local match_module = require("axelcool1234.helix.match")
local flash_module = require("axelcool1234.helix.flash")
local format_module = require("axelcool1234.helix.format")
local alignment = require("axelcool1234.helix.alignment")
local join_module = require("axelcool1234.helix.join")
local layout_module = require("axelcool1234.helix.layout")
local line_breaks = require("axelcool1234.helix.line_breaks")
local paste_module = require("axelcool1234.helix.paste")
local replace_module = require("axelcool1234.helix.replace")
local paragraph = require("axelcool1234.helix.paragraph")
local picker_location = require("axelcool1234.helix.picker_location")
local rotate = require("axelcool1234.helix.rotate")
local window_module = require("axelcool1234.helix.window")
local buffer_navigation = require("axelcool1234.helix.buffer_navigation")
local position = require("axelcool1234.helix.position")
local range_module = require("axelcool1234.helix.range")
local selection_module = require("axelcool1234.helix.selection")
local selection_commands = require("axelcool1234.helix.selection_commands")
local selection_edit = require("axelcool1234.helix.selection_edit")
local integer = require("axelcool1234.helix.integer")
local case_module = require("axelcool1234.helix.case")
local comments = require("axelcool1234.helix.comments")
local changes = require("axelcool1234.helix.changes")
local diagnostics = require("axelcool1234.helix.diagnostics")
local repeat_module = require("axelcool1234.helix.repeat_motion")
local regex = require("axelcool1234.helix.regex")
local search_module = require("axelcool1234.helix.search")
local syntax_navigation = require("axelcool1234.helix.syntax_navigation")

local M = {}

local function refresh_lualine()
  local ok, lualine = pcall(require, "lualine")
  if ok then
    pcall(lualine.refresh, {
      force = true,
      place = { "statusline" },
      trigger = "autocmd",
    })
  end
end

local function feedkeys(keys, mode)
  local termcodes = vim.api.nvim_replace_termcodes(keys, true, false, true)
  vim.api.nvim_feedkeys(termcodes, mode or "m", false)
end

local function getcharstr()
  local ok, char = pcall(vim.fn.getcharstr)
  if not ok or char == "\027" then
    return nil
  end

  return char
end

local state = state_module.new({
  refresh_statusline = refresh_lualine,
})

local motion = motion_module.new({
  state = state,
})

local history = history_module.new({
  state = state,
})

local insert = insert_module.new({
  state = state,
  state_module = state_module,
  insert_preview = insert_preview,
  history = history,
})

local repeat_motion = repeat_module.new()
local match = match_module.new({
  state = state,
  state_module = state_module,
  position = position,
  history = history,
  getcharstr = getcharstr,
  repeat_motion = repeat_motion,
})

local registers = registers_module.new({
  state = state,
  getcharstr = getcharstr,
  refresh_statusline = refresh_lualine,
})

local macro = macro_module.new(registers, refresh_lualine)

local layout = layout_module.new(state, history)
local put = paste_module.new(state, registers, history)
local editing = selection_edit.new(state, history, registers, insert)

history.attach()

local current_buffer = vim.api.nvim_get_current_buf
local current_selection = state.current_selection
local current_preview_selection = state.preview_selection

local jumplist = jumplist_module.new({
  capture = state.capture_snapshot,
  restore = function(snapshot)
    snapshot.extend_mode = state.extend_mode_active()
    state.restore_snapshot(snapshot)
  end,
})
local jumps = jump_commands.new(state, motion, jumplist)
local push_jump_if_moved = jumps.push_if_moved
M.goto_last_line = jumps.goto_last_line
M.goto_line = jumps.goto_line
M.goto_file_start = jumps.goto_file_start
M.goto_column = jumps.goto_column
M.goto_last_modification = jumps.goto_last_modification
M.save_selection_to_jumplist = jumps.save
M.prepare_jumplist_jump = jumps.prepare
M.jump_backward = jumps.backward
M.jump_forward = jumps.forward
M.jump_to_jumplist = jumps.jump_to
M.jumplist_items = jumplist.items

local flash = flash_module.new({
  state = state,
  getcharstr = getcharstr,
  push_snapshot = jumplist.push_snapshot,
})

local search = search_module.new({
  state = state,
  registers = registers,
  feedkeys = feedkeys,
  push_snapshot = function(snapshot)
    jumplist.push_snapshot(snapshot, "search")
  end,
})

function M.search_regex()
  search.start("forward")
end

function M.search_regex_backward()
  search.start("backward")
end

M.search_next = search.next

function M.search_selection()
  search.from_selection(false)
end

function M.search_selection_detect_word_boundaries()
  search.from_selection(true)
end

local regex_selection = regex.new({
  state = state,
  registers = registers,
  search = search,
  capture = state.capture_snapshot,
  push_snapshot = jumplist.push_snapshot,
})
M.filter_selections_by_regex = regex_selection.filter
M.select_regex_matches = regex_selection.select
M.split_selection_by_regex = regex_selection.split

function M.exit_select_mode()
  if state.consume_pending_escape() then
    return
  end

  if state.preview_active() or state.extend_mode_active() then
    state.exit_extend_mode()
    return
  end
  feedkeys("<Esc>", "n")
end

function M.normal_motion(keys)
  return motion.normal(keys)
end

function M.apply_word_motion(target, count_override)
  motion.apply_word(target, count_override)
end

M.find_char_motion = find_char.mapping(motion.find_char, repeat_motion, getcharstr)

M.flash_jump = flash.jump
M.flash_treesitter = flash.select_syntax

function M.scroll_half_page(direction, count_override)
  motion.scroll_half_page(direction, count_override)
end

function M.scroll_page(direction, count_override)
  motion.scroll_page(direction, count_override)
end

function M.repeat_last_motion()
  repeat_motion.replay(false)
end

function M.repeat_last_motion_reverse()
  repeat_motion.replay(true)
end

M.record_macro = macro.record
M.replay_macro = macro.replay

M.goto_line_start = motion.goto_line_start

function M.goto_line_end()
  motion.normal("$")()
end

function M.goto_first_nonblank()
  motion.normal("^")()
end

function M.move_textual_line_down()
  motion.normal("j")()
end

function M.move_visual_line_down()
  motion.normal("gj")()
end

function M.move_visual_line_up()
  motion.normal("gk")()
end

function M.goto_window_position(keys)
  motion.normal(keys)()
end

local navigation = buffer_navigation.new({
  capture = state.capture_snapshot,
  push_if_moved = push_jump_if_moved,
})
M.goto_last_accessed_file = navigation.goto_last_accessed
M.goto_last_modified_file = navigation.goto_last_modified

local window = window_module.new(state, jumplist, navigation)
M.transpose_splits = window.transpose_splits
M.swap_with_window = window.swap_with
M.split_current_view = window.split_current_view
M.new_scratch_split = window.new_scratch_split
M.toggle_focus_window = window.toggle_focus

local diagnostic_commands = diagnostics.new({
  state = state,
  capture = state.capture_snapshot,
  push_if_moved = push_jump_if_moved,
  repeat_motion = repeat_motion,
})
M.goto_diagnostic = diagnostic_commands.goto_diagnostic
M.goto_edge_diagnostic = diagnostic_commands.goto_edge_diagnostic

M.goto_change = changes.new({
  state = state,
  capture = state.capture_snapshot,
  push_if_moved = push_jump_if_moved,
  repeat_motion = repeat_motion,
})

local syntax = syntax_navigation.new({
  match = match,
  repeat_motion = repeat_motion,
  capture = state.capture_snapshot,
  push_if_moved = push_jump_if_moved,
})
M.goto_textobject = syntax.goto_textobject
M.goto_treesitter_sibling = syntax.goto_sibling
M.goto_treesitter_sibling_edge = syntax.goto_sibling_edge
M.goto_treesitter_child = syntax.goto_child

M.expand_selection = match.expand_selection
M.shrink_selection = match.shrink_selection
M.select_treesitter_sibling = match.select_sibling
M.select_all_treesitter_siblings = match.select_all_siblings
M.select_all_treesitter_children = match.select_all_children
M.move_parent_node_boundary = match.move_parent_node_boundary

M.goto_paragraph = paragraph.new({
  state = state,
  capture = state.capture_snapshot,
  push_if_moved = push_jump_if_moved,
  repeat_motion = repeat_motion,
})

M.add_newline_relative = line_breaks.new(state, history, repeat_motion)

function M.goto_file_targets()
  require("axelcool1234.helix.file_targets").open(current_selection(), M.prepare_jumplist_jump)
end

function M.insert_at_line_start()
  insert.at_line_boundary("start")
end

function M.insert_at_line_end()
  insert.at_line_boundary("end")
end

function M.open_line_below()
  insert.open_line("o")
end

function M.open_line_above()
  insert.open_line("O")
end

M.change_selection = editing.change

function M.insert_mode()
  insert.at_selection_edge("start")
end

function M.append_mode()
  insert.at_selection_edge("end")
end

function M.paste_after(register_name)
  put(register_name, true)
end

function M.paste_before(register_name)
  put(register_name, false)
end

M.yank_selection = editing.yank
M.yank_primary_selection = editing.yank_primary

M.current_selection = current_selection

M.preview_selection = current_preview_selection

M.primary_range = state.primary_range

local replace = replace_module.new(state, history, registers, getcharstr)
M.replace_selection_with_char = replace.char
M.replace_selection_with_yank = replace.yank

M.set_selection_case = case_module.new(state, history)

function M.toggle_selection_case()
  M.set_selection_case("toggle")
end

local selection = selection_commands.new(state)
M.trim_current_preview_selection = selection.trim
M.keep_primary_selection_or_cursor = selection.keep_primary_or_cursor
M.flip_selection_direction = selection.flip
M.ensure_forward_selection_direction = selection.ensure_forward
M.collapse_selections_to_cursors = selection.collapse
M.select_whole_buffer = selection.whole_buffer
M.extend_line = selection.extend_line
M.copy_selection_on_adjacent_line = selection.copy_adjacent_line
M.split_selection_by_line = selection.split_by_line
M.extend_to_line_bounds = selection.extend_to_line_bounds
M.shrink_to_line_bounds = selection.shrink_to_line_bounds
M.merge_selections = selection.merge
M.remove_primary_selection = selection.remove_primary
M.toggle_select_mode = selection.toggle_select_mode

M.delete = editing.delete

M.select_register = registers.select
M.clear_selected_register = registers.clear_selected
M.register_selectable_names = registers.selectable_names
M.which_key_registers = registers.which_key_entries
M.which_key_register_items = registers.which_key_items
M.read_register = registers.read

function M.select_picker_location(item, whole_line)
  if not item then
    return false
  end
  local buffer = current_buffer()
  local entry = picker_location.range(buffer, item, whole_line)
  state.set_preview_selection(selection_module.single(buffer, entry), { sync_history = false })
  state.exit_extend_mode()
  return true
end

M.undo = history.undo
M.redo = history.redo
M.earlier = history.earlier
M.later = history.later

M.surround_add = match.surround_add
M.surround_delete = match.surround_delete
M.surround_replace = match.surround_replace
M.surround_delete_nearest = match.surround_delete_nearest
M.select_around_pair = match.select_around_pair
M.select_inside_pair = match.select_inside_pair
M.goto_match = match.goto_match

function M.shift_right()
  layout.shift(true, vim.v.count1)
end

function M.shift_left()
  layout.shift(false, vim.v.count1)
end

local comment_commands = comments.new(state, history)
M.toggle_line_comments = comment_commands.toggle_lines
M.toggle_comments = M.toggle_line_comments
M.toggle_block_comments = comment_commands.toggle_blocks

local integer_commands = integer.new(state, history, registers)
M.increment = integer_commands.increment
M.decrement = integer_commands.decrement

local formatter = format_module.new({
  state = state,
  history = history,
  is_replaying_macro = macro.is_replaying,
})
M.format_selections = formatter.format_selections

M.join_selections = join_module.new(state, history)
M.align_selections = alignment.new(state, history)

local rotations = rotate.new(state, history)
M.rotate_selections = rotations.primary
M.rotate_selection_contents = rotations.contents

function M.setup_autocmds()
  local group = vim.api.nvim_create_augroup("axelcool1234-helix-preview", { clear = true })

  navigation.attach(group)

  vim.api.nvim_create_autocmd({ "BufLeave", "WinLeave" }, {
    group = group,
    callback = state.deactivate_view,
  })

  vim.api.nvim_create_autocmd({ "BufEnter", "WinEnter" }, {
    group = group,
    callback = function()
      state.activate_view()
      state.exit_extend_mode()
    end,
  })

  vim.api.nvim_create_autocmd("InsertEnter", {
    group = group,
    callback = state.clear_preview_for_native_insert,
  })

  vim.api.nvim_create_autocmd("CursorMoved", {
    group = group,
    callback = function()
      if search.consume_cursor_move() then
        return
      end

      if state.consume_pending_escape() then
        return
      end

      state.clear_displaced_preview()
    end,
  })

  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(args)
      formatter.cancel(args.buf)
      history.clear_buffer(args.buf)
      jumplist.remove_buffer(args.buf)
      state.forget_buffer(args.buf)
    end,
  })

  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    callback = function(args)
      local win = tonumber(args.match)
      if win then
        jumplist.remove_view(win)
        state.forget_view(win)
      end
    end,
  })
end

return M
