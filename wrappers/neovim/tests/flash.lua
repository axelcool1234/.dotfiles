require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")
local position = require("axelcool1234.helix.position")

local function closest_match(buffer, rows, origin, pattern)
  local regex = "\\V" .. pattern:gsub("\\", "\\\\")
  if vim.o.ignorecase then
    regex = regex .. (vim.o.smartcase and pattern:find("[A-Z]") and "\\C" or "\\c")
  end

  local win = vim.api.nvim_get_current_win()
  local visible = vim.fn.getwininfo(win)[1]
  local width = vim.api.nvim_win_get_width(win)
  local origin_line = rows[origin[1]]
  local origin_col = position.grapheme_col_from_byte_col0(origin_line, origin[2])
  local best
  for row = visible.topline, math.min(visible.botline, vim.api.nvim_buf_line_count(buffer)) do
    local line = rows[row]
    local offset = 0
    while true do
      local found = vim.fn.matchstrpos(line, regex, offset)
      if found[2] < 0 then
        break
      end
      local col = position.grapheme_col_from_byte_col0(line, found[2])
      if row ~= origin[1] or col ~= origin_col then
        local distance = math.abs(row - origin[1]) * width + math.abs(col - origin_col)
        if not best or distance < best.distance then
          best = { row, position.byte_col0_from_grapheme_col(line, col), distance = distance }
        end
      end
      offset = math.max(found[3], found[2] + 1)
    end
  end
  return best and { best[1], best[2] } or origin
end

local seed = 84391
local function pick(count)
  seed = seed * 48271 % 2147483647
  return seed % count + 1
end

local needles = { "a", "A", "é", "É", "界", "aa", "界a", "\\", "[", "]", "x", "<", "|", " " }
local fragments = { "aaa", "AaA", "abc", "é", "Éclair", "界a", "👩‍💻", "[", "]", "\\", "xa", "xA", "100" }
local original_getcharstr = vim.fn.getcharstr
local original_echo = vim.api.nvim_echo
local original_ignorecase, original_smartcase = vim.o.ignorecase, vim.o.smartcase
local original_wrap = vim.wo.wrap

local ok, err = xpcall(function()
  vim.cmd.enew({ bang = true })
  vim.wo.wrap = false
  local buffer = vim.api.nvim_get_current_buf()
  vim.api.nvim_echo = function() end
  for trial = 1, 168 do
    local needle = needles[(trial - 1) % #needles + 1]
    vim.o.ignorecase = trial % 2 == 0
    vim.o.smartcase = trial % 3 == 0
    local rows = {}
    for row = 1, 4 do
      local parts = {}
      for i = 1, pick(13) do
        parts[i] = fragments[pick(#fragments)]
      end
      rows[row] = table.concat(parts, pick(2) == 1 and " " or "\t")
    end
    rows[4] = rows[4] .. " " .. needle .. " " .. needle
    if trial % 4 == 0 then
      rows[2] = rows[2] .. (" " .. needle .. " 👩‍💻é"):rep(20)
    end
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, rows)
    local row = pick(#rows)
    local col = pick(position.grapheme_count(rows[row]))
    local origin = { row, position.byte_col0_from_grapheme_col(rows[row], col) }
    vim.api.nvim_win_set_cursor(0, origin)
    vim.cmd.redraw()
    local expected = closest_match(buffer, rows, origin, needle)
    local key = 0
    vim.fn.getcharstr = function()
      key = key + 1
      if key <= vim.fn.strchars(needle) then
        return vim.fn.strcharpart(needle, key - 1, 1)
      end
      return key == vim.fn.strchars(needle) + 1 and "\r" or nil
    end
    helix.flash_jump()
    local actual = vim.api.nvim_win_get_cursor(0)
    assert(vim.deep_equal(actual, expected),
      ("Flash target mismatch in trial %d for %q from %s: got %s, expected %s")
        :format(trial, needle, vim.inspect(origin), vim.inspect(actual), vim.inspect(expected)))
  end
end, debug.traceback)

vim.fn.getcharstr = original_getcharstr
vim.api.nvim_echo = original_echo
vim.o.ignorecase, vim.o.smartcase = original_ignorecase, original_smartcase
vim.wo.wrap = original_wrap
assert(ok, err)
print("flash-tests-ok (168 comparisons)")
