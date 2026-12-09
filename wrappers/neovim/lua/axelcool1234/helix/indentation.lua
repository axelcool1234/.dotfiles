local position = require("axelcool1234.helix.position")
local range = require("axelcool1234.helix.range")

local M = {}

-- Helix measures indentation with a fixed tab width.
local function fixed_tab_indent(line, tabstop)
  local width = 0
  for char in line:gmatch("[ \t]") do
    width = width + (char == "\t" and tabstop - width % tabstop or 1)
  end
  return width
end

-- Textobject evaluation is synchronous in the current buffer. Reuse both
-- indentation levels and the last run at each threshold within this command.
function M.textobject(buffer, count, around)
  local options = vim.bo[buffer]
  local tabstop = options.tabstop
  local shiftwidth = options.shiftwidth > 0 and options.shiftwidth or tabstop
  local variable_tabs = options.vartabstop ~= ""
  local last_row = position.logical_line_count(buffer)
  local levels = {}
  local runs = { [-1] = {}, [1] = {} }

  local function level(row)
    if levels[row] == nil then
      local line = position.line_text(buffer, row)
      if line == "" then
        levels[row] = -1
      else
        local width = variable_tabs and fixed_tab_indent(line:match("^[ \t]*"), tabstop) or vim.fn.indent(row)
        levels[row] = math.floor(width / shiftwidth)
      end
    end
    return levels[row]
  end

  local function edge(row, step, minimum)
    local cache = runs[step]
    local run = cache[minimum]
    local first = row + step
    local next_row = first
    while next_row >= 1 and next_row <= last_row do
      if run and next_row >= run.first and next_row <= run.last then
        next_row = run.edge + step
        break
      end
      local indent = level(next_row)
      if indent == -1 then
        if not around then break end
      elseif minimum < 0 or indent < minimum then
        break
      end
      next_row = next_row + step
    end

    local last = next_row - step
    if last ~= row then
      if run and last == run.edge then
        first = step < 0 and math.max(first, run.last) or math.min(first, run.first)
      end
      cache[minimum] = { first = math.min(first, last), last = math.max(first, last), edge = last }
    end
    return last
  end

  return function(source)
    local first, last = source:line_span()
    local minimum
    for row = first, last do
      local indent = level(row)
      if indent >= 0 then
        minimum = math.min(minimum or indent, indent)
        if minimum == 0 then break end
      end
    end
    if minimum == nil then
      return source
    end

    minimum = minimum + 1 - count
    first = edge(first, -1, minimum)
    last = edge(last, 1, minimum)
    local from = position.boundary(first, 0)
    local to = position.boundary(last, position.grapheme_count(position.line_text(buffer, last)))
    if source:direction() < 0 then
      from, to = to, from
    end
    return range.from_boundaries(buffer, from, to)
  end
end

return M
