require("axelcool1234.options")
require("axelcool1234.remaps")

local helix = require("axelcool1234.helix")
local position = require("axelcool1234.helix.position")
local buffer = vim.api.nvim_get_current_buf()
local line_ending = vim.bo[buffer].fileformat == "dos" and "\r\n" or "\n"
local native_cascade_edits
local native_namespace
if arg[8] == "multicursor" then
  native_cascade_edits = 0
  native_namespace = vim.api.nvim_create_namespace("nvim.multicursor")
  vim.api.nvim_buf_attach(buffer, false, {
    on_lines = function()
      if vim.v.cascading then
        native_cascade_edits = native_cascade_edits + 1
      end
    end,
  })
end

local function line_offset(row)
  return vim.api.nvim_buf_get_offset(buffer, row) + row * (#line_ending - 1)
end

local parser
if arg[6] == "source" then
  -- nvim -l skips plugin startup and filetype detection.
  vim.cmd.runtime("plugin/filetypes.lua")
  vim.cmd("filetype plugin on")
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

if arg[9] == "git" then
  vim.cmd.runtime("after/plugin/gitsigns.lua")
  require("gitsigns").attach(buffer)
  local ready = vim.wait(3000, function()
    local status = vim.b[buffer].gitsigns_status_dict
    return status ~= nil and status.added ~= nil
  end, 10)
  assert(ready, "Gitsigns did not finish computing the Git fixture's diff")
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
  -- Keep typed input out of :normal's execution context so Neovim can
  -- cascade the recorded Insert commands when a macro is replayed.
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, true, true), "xt!", false)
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
if arg[10] and arg[10] ~= "" then
  for _, batch in ipairs(vim.json.decode(arg[10])) do
    local drained = false
    vim.schedule(function()
      drained = true
    end)
    assert(vim.wait(1000, function()
      return drained
    end, 1), "input batch did not drain")
    feed(batch)
  end
end
assert(vim.v.errmsg == "", vim.v.errmsg)

buffer = vim.api.nvim_get_current_buf()
line_ending = vim.bo[buffer].fileformat == "dos" and "\r\n" or "\n"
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
  native_cascade_edits = native_cascade_edits,
  native_cursors_remaining = native_namespace and #vim.api.nvim_buf_get_extmarks(buffer, native_namespace, 0, -1, {}),
}), "\n")
