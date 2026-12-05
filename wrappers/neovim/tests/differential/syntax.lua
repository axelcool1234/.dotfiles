-- Load the same nvim-treesitter filetype aliases as the replay adapter.
vim.cmd.runtime("plugin/filetypes.lua")
vim.cmd.filetype("detect")
local buffer = vim.api.nvim_get_current_buf()
local parser = vim.treesitter.get_parser(buffer, nil, { error = false })
local sites, pairs = {}, {}

if parser then
  parser:parse(true)
  local lines = vim.api.nvim_buf_get_lines(buffer, 0, -1, false)
  local crlf = vim.bo[buffer].fileformat == "dos"
  local position = arg[1] == "edges" and require("axelcool1234.helix.position") or nil
  local open_for = { [")"] = "(", ["]"] = "[", ["}"] = "{", [">"] = "<", ["⟩"] = "⟨" }
  local symmetric = { ['"'] = true, ["'"] = true, ["`"] = true, ["$"] = true }

  local function offset(row, col)
    return vim.api.nvim_buf_get_offset(buffer, row) + (crlf and row or 0) + col
  end

  local function token(node)
    local row, col, end_row, end_col = node:range()
    if row == end_row and end_col - col <= 3 and lines[row + 1] then
      return lines[row + 1]:sub(col + 1, end_col)
    end
  end

  local function add_site(kind, row, col)
    if lines[row + 1] and col < #lines[row + 1] then
      sites[kind] = sites[kind] or {}
      table.insert(sites[kind], offset(row, col))
    end
  end

  local function add_pair(kind, opening, closing)
    local row, col = opening:start()
    local end_row, end_col = opening:end_()
    local close_row, close_col = closing:start()
    local close_end_row, close_end_col = closing:end_()
    local first, interior, last = offset(row, col), offset(end_row, end_col), offset(close_row, close_col)
    if interior < last then
      pairs[#pairs + 1] = { kind = kind, bytes = { first, interior, last, offset(close_end_row, close_end_col) } }
    end
  end

  parser:for_each_tree(function(tree, language_tree)
    local lang = language_tree:lang()
    local pending = { tree:root() }
    while #pending > 0 do
      local node = table.remove(pending)
      local row, col, end_row, end_col = node:range()
      if node:named() and not node:missing() then
        local kind = lang .. ":" .. node:type()
        if row ~= end_row then
          kind = kind .. ":multiline"
        end
        add_site(kind, row, col)
        if position then
          if end_col == 0 and row < end_row then
            end_row = end_row - 1
            end_col = #(lines[end_row + 1] or "")
          end
          local line = lines[end_row + 1]
          if end_col > 0 and line then
            local grapheme = position.grapheme_col_from_byte_col0(line, end_col - 1)
            local last_col = position.byte_col0_from_grapheme_col(line, grapheme)
            if end_row > row or last_col > col then
              add_site(kind .. ":end", end_row, last_col)
            end
          end
        end
      end

      local kind = lang .. ":" .. node:type()
      local first = node:child(0)
      local last = first and node:child(node:child_count() - 1)
      if first and last and first:id() ~= last:id() then
        local text = token(first)
        if symmetric[text] and token(last) == text then
          add_pair(kind, first, last)
        end
      end

      local openings = {}
      for child in node:iter_children() do
        pending[#pending + 1] = child
        if not child:named() and not child:missing() then
          local text = token(child)
          local opening = open_for[text]
          if opening and openings[#openings] and token(openings[#openings]) == opening then
            add_pair(kind, table.remove(openings), child)
          elseif text == "(" or text == "[" or text == "{" or text == "<" or text == "⟨" then
            openings[#openings + 1] = child
          end
        end
      end
    end
  end)
end

io.stdout:write(vim.json.encode({ sites = next(sites) and sites or vim.empty_dict(), pairs = pairs }), "\n")
