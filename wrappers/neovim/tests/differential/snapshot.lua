require("axelcool1234.options")
require("axelcool1234.remaps")

local helix = require("axelcool1234.helix")
local position = require("axelcool1234.helix.position")
local buffer = vim.api.nvim_get_current_buf()
local line_ending = vim.bo[buffer].fileformat == "dos" and "\r\n" or "\n"
local function line_offset(row)
  return vim.api.nvim_buf_get_offset(buffer, row) + row * (#line_ending - 1)
end

local parser
if arg[6] == "source" then
  -- nvim -l skips plugin startup and filetype detection.
  vim.cmd.runtime("plugin/filetypes.lua")
  vim.cmd.runtime("after/plugin/treesitter.lua")
  if arg[5] == "lsp" then
    vim.cmd.runtime("after/plugin/lsp-config.lua")
    local filetype = vim.filetype.match({ buf = buffer })
    if filetype == "typst" then
      vim.lsp.config("tinymist", {
        cmd = { "tinymist" },
        filetypes = { "typst" },
        root_dir = vim.uv.cwd(),
      })
      vim.lsp.enable("tinymist")
    elseif filetype == "lean" then
      require("lean").setup({ infoview = { autoopen = false } })
    elseif filetype == "python" or filetype == "rust" then
      local name = filetype == "python" and "ty" or "rust-analyzer"
      vim.lsp.config(name, {
        cmd = filetype == "python" and { "ty", "server" } or { "rust-analyzer" },
        filetypes = { filetype },
        root_dir = vim.uv.cwd(),
      })
      vim.lsp.enable(name)
    end
  end
  vim.cmd.filetype("detect")
  parser = vim.treesitter.get_parser(buffer)
  if parser then
    parser:parse()
  end
end

local function language_servers()
  local names = {}
  for _, client in ipairs(vim.lsp.get_clients({ bufnr = buffer })) do
    if client.initialized then
      names[#names + 1] = client.name
    end
  end
  table.sort(names)
  return names
end

if arg[5] == "lsp" then
  local attached = vim.wait(10000, function()
    return #language_servers() > 0
  end, 10)
  assert(attached, "No Neovim language server initialized within 10 seconds")
end

if arg[7] == "logical-lines" then
  vim.wo.wrap = false
end

-- Match the cursor used by Helix when no file position was specified.
local cursor_byte = tonumber(arg[4]) or 0
local cursor = { 1, 0 }
for row, line in ipairs(vim.api.nvim_buf_get_lines(buffer, 0, -1, false)) do
  local col = cursor_byte - line_offset(row - 1)
  if col >= 0 and col < #line then
    cursor = { row, col }
    break
  end
end
vim.api.nvim_win_set_cursor(0, cursor)
local function feed(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, true, true), "xt", false)
end

vim.v.errmsg = ""
if arg[1] ~= "" then
  feed(arg[1])
end
if arg[3] == "typed" then
  assert(helix.preview_selection(), "typing should leave an active selection before the motions")
end
if arg[2] ~= "" then
  feed(arg[2])
end
assert(vim.v.errmsg == "", vim.v.errmsg)

local text = table.concat(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), line_ending)
local last_row = position.line_count(buffer)
if position.has_final_newline(buffer) then
  text = text .. line_ending
end

local function offset(point)
  if point.row > last_row then
    return #text
  end
  local row, col = position.boundary_to_byte(buffer, point)
  return line_offset(row) + col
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
  parser = parser and parser:lang() or vim.NIL,
  lsp = language_servers(),
}), "\n")
