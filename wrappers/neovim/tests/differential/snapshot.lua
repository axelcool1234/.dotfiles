require("axelcool1234.options")
require("axelcool1234.remaps")

local helix = require("axelcool1234.helix")
local position = require("axelcool1234.helix.position")
local buffer = vim.api.nvim_get_current_buf()

-- Match the cursor used by Helix when no file position was specified.
vim.api.nvim_win_set_cursor(0, { 1, 0 })
local keys = vim.api.nvim_replace_termcodes(arg[1], true, false, true)
vim.v.errmsg = ""
vim.api.nvim_feedkeys(keys, "xt", false)
assert(vim.v.errmsg == "", vim.v.errmsg)

local text = table.concat(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), "\n")
local last_row = position.line_count(buffer)
if position.has_final_newline(buffer) then
  text = text .. "\n"
end

local function offset(point)
  if point.row > last_row then
    return #text
  end
  local row, col = position.boundary_to_byte(buffer, point)
  return vim.api.nvim_buf_get_offset(buffer, row) + col
end

local selection = helix.current_selection()
local ranges = {}
for index, range in ipairs(selection.ranges) do
  ranges[index] = {
    anchor = offset(range.anchor),
    head = offset(range.head),
    cursor = offset(position.boundary_before_cell(buffer, range:cursor())),
  }
end

io.stdout:write(vim.json.encode({
  text = text,
  mode = vim.g.helix_mode_label:lower(),
  primary_index = selection.primary_index - 1,
  ranges = ranges,
}), "\n")
