local picker = require("axelcool1234.helix.picker_location")

local buffer = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_name(buffer, vim.fn.tempname())
local clusters = { { "é", " ", "文" }, { "a", "👩‍💻", "q" }, {}, { "∀", "β" } }
local lines, endpoints = {}, {}
for row, line in ipairs(clusters) do
  lines[row] = table.concat(line)
  local byte = 0
  for index, cluster in ipairs(line) do
    for codepoint = 0, vim.str_utfindex(cluster, "utf-32") - 1 do
      local offset = vim.str_byteindex(cluster, "utf-32", codepoint)
      endpoints[#endpoints + 1] = {
        row = row,
        byte = byte + offset,
        lower = index - 1,
        upper = codepoint == 0 and index - 1 or index,
      }
    end
    byte = byte + #cluster
  end
  endpoints[#endpoints + 1] = { row = row, byte = byte, lower = #line, upper = #line }
end
endpoints[#endpoints + 1] = { row = #lines + 1, byte = 0, lower = 0, upper = 0 }

vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
vim.bo[buffer].endofline = true

local function lsp_position(point, encoding)
  local line = lines[point.row] or ""
  return { line = point.row - 1, character = vim.str_utfindex(line, encoding, point.byte) }
end

local uri = vim.uri_from_bufnr(buffer)
local tested = 0
for _, encoding in ipairs({ "utf-8", "utf-16", "utf-32" }) do
  for start_index, first in ipairs(endpoints) do
    for end_index = start_index, #endpoints do
      local last = endpoints[end_index]
      local item = vim.lsp.util.locations_to_items({ {
        uri = uri,
        range = { start = lsp_position(first, encoding), ["end"] = lsp_position(last, encoding) },
      } }, encoding)[1]
      local selected = picker.range(buffer, item)
      local expected_from = { row = first.row, col = first.lower }
      local expected_to = start_index == end_index and expected_from or { row = last.row, col = last.upper }
      local label = ("%s, endpoints %d to %d"):format(encoding, start_index, end_index)
      assert(vim.deep_equal(selected:from(), expected_from), label .. " start")
      assert(vim.deep_equal(selected:to(), expected_to), label .. " end")
      assert(vim.deep_equal(selected:cursor(), { first.row, first.lower + 1 }), label .. " cursor")
      assert(selected:is_empty() == (start_index == end_index), label .. " empty range")
      tested = tested + 1
    end
  end
end

vim.api.nvim_buf_delete(buffer, { force = true })
print(("picker-location-tests-ok (%d LSP ranges)"):format(tested))
