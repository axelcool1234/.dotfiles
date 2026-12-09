local position = require("axelcool1234.helix.position")

local M = {}

local scheme = "[A-Za-z][A-Za-z0-9+.-]*://"
-- Use the fixed filename punctuation for ASCII and Neovim's keyword class
-- for non-ASCII characters, including letters in nested paths.
local path_char = [[%([A-Za-z0-9_@.#+$%?!,;~&-]|%([\x00-\x7f]@!\k)|\\[ \t])]]
local path_part = [[%(\$\{[A-Za-z0-9_]+\}|]] .. path_char .. [[)]]
local path_component = [[%(]] .. path_part .. [[|[=])+]]
local path_pattern = vim.regex(
  [[\v]] .. scheme .. [[%(]] .. path_char .. [[|[/:=])*|]]
    .. path_part .. [[*%(%(/]] .. path_component .. [[)+/?|/)|]] .. path_part .. [[+]]
)

local function path_near_cursor(buffer, range)
  local row, cursor = position.byte_before_cell(buffer, range:cursor())
  local line = position.line_text(buffer, row + 1)
  if line == "" then
    return nil
  end
  -- Match Helix's bounded lookaround. Round the cuts out to UTF-8 boundaries.
  local first = math.min(#line, math.max(1, cursor + 1 - 1000))
  local last = math.min(#line, cursor + 1000)
  local offset = first - 1 + vim.str_utf_start(line, first)
  last = last + vim.str_utf_end(line, last)
  while offset <= cursor + 1 do
    local from, to = path_pattern:match_line(buffer, row, offset, last)
    if not from or offset + from > cursor + 1 then
      break
    end
    -- A cursor on the adjacent quote or brace can still select the path.
    if cursor <= offset + to then
      return line:sub(offset + from + 1, offset + to)
    end
    offset = offset + to
  end
end

local function targets(selection)
  local range = selection:primary()
  if selection:len() == 1 and not range:is_empty() and position.cells_equal(range:start_cell(), range:end_cell()) then
    return { path_near_cursor(selection.buffer, range) or range:text() }
  end

  local paths = {}
  for _, entry in ipairs(selection.ranges) do
    local target = vim.trim(entry:text())
    if target ~= "" then
      paths[#paths + 1] = target
    end
  end
  return paths
end

local function resolve(target, base_dir)
  -- Expand path variables without interpreting %, #, or wildcards as Ex syntax.
  target = target:gsub("^~[%w_.-]+", vim.fn.expand)
  target = target:gsub("%$({?)([%w_]+)(}?)", function(open, name, close)
    if open == "{" and close == "" then
      return nil
    end
    local value = vim.env[name]
    if value then
      return value .. (open == "" and close or "")
    end
  end)
  local expand_home = target == "~" or vim.startswith(target, "~/")
  local absolute = vim.fs.abspath(target, { cwd = base_dir, plain = not expand_home })
  return vim.fs.normalize(absolute, { plain = true })
end

function M.open(selection, prepare_jump)
  local name = vim.api.nvim_buf_get_name(selection.buffer)
  local base_dir = name ~= "" and vim.fs.dirname(name) or vim.uv.cwd()
  for _, target in ipairs(targets(selection)) do
    if target:match("^" .. scheme) then
      vim.ui.open(target)
    elseif vim.trim(target) ~= "" then
      local path = resolve(target, base_dir)
      if vim.fn.isdirectory(path) == 1 then
        require("axelcool1234.pickers").find_files_in_directory(path)
      else
        local commit_jump = prepare_jump("goto-file")
        local ok, err = pcall(vim.cmd.edit, {
          args = { path },
          magic = { file = false, bar = false },
        })
        if ok then
          commit_jump()
        else
          vim.notify(err, vim.log.levels.ERROR)
        end
      end
    end
  end
end

return M
