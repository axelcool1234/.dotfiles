require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")
local position = require("axelcool1234.helix.position")
local range = require("axelcool1234.helix.range")
local textobjects = require("axelcool1234.helix.treesitter_textobjects")

vim.cmd.tabnew()
local buffer = vim.api.nvim_get_current_buf()
vim.bo.filetype = "lua"
local lines = { "-- first" }
vim.list_extend(lines, vim.fn["repeat"]({ "" }, 128))
lines[#lines + 1] = "-- second"
for i = 1, 72 do
  vim.list_extend(lines, {
    ("local function outer%d(first,"):format(i),
    "  second)",
    "  local nested = function() return 'é👩‍💻' end",
    "  local entries = { key = '界', other = nested() }",
    "  return first, second",
    "end",
    "",
  })
end
vim.list_extend(lines, { "local function unfinished(x,", "  y)", "  return '薄'" })

vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
local runtime = assert(vim.g.helix_query_runtime or vim.env.NVIM_HELIX_QUERY_RUNTIME, "the wrapper supplies Helix queries")
local query = vim.treesitter.query.parse("lua", table.concat(vim.fn.readfile(vim.fs.joinpath(runtime, "lua/textobjects.scm")), "\n"))
local objects = { "function", "parameter", "entry", "comment" }

local function whole_tree_captures(tree)
  local captures = {}
  for _, match in query:iter_matches(tree:root(), buffer, 0, -1) do
    for id, nodes in pairs(match) do
      local sr, sc, start_byte = nodes[1]:start()
      local er, ec, end_byte = nodes[#nodes]:end_()
      local entry = range.from_byte_range(buffer, sr, sc, er, ec)
      if entry:is_empty() then
        local cursor = entry:cursor()
        entry = range.from_span_cells(buffer, cursor, cursor)
      end
      local name = query.captures[id]
      captures[name] = captures[name] or {}
      local first = vim.api.nvim_buf_get_offset(buffer, sr) + sc
      local last = vim.api.nvim_buf_get_offset(buffer, er) + ec
      assert(start_byte == first and end_byte == last, "native capture bytes should use Neovim buffer offsets")
      local length = last - first
      table.insert(captures[name], { entry = entry, length = length })
    end
  end
  return captures
end

local function reference(captures, source)
  local from, to = source:from(), source:to()
  local best
  for _, candidate in ipairs(captures or {}) do
    if position.compare_boundaries(candidate.entry.anchor, from) <= 0
      and position.compare_boundaries(candidate.entry.head, to) >= 0
      and (not best or candidate.length < best.length) then
      best = candidate
    end
  end
  return best and best.entry
end

local seed = 31391
local function pick(count)
  seed = seed * 48271 % 2147483647
  return seed % count + 1
end

local comparisons = 0
for _, final_newline in ipairs({ true, false }) do
  vim.bo.endofline = final_newline
  vim.bo.fileformat = final_newline and "unix" or "dos"
  local parser = assert(vim.treesitter.get_parser(buffer, "lua"))
  local tree = parser:parse(true)[1]
  local captures = whole_tree_captures(tree)
  local scan = assert(textobjects.new(buffer))
  local gap = scan.containing(range.cursor_cell(buffer, { 65, 1 }), "comment", true)
  assert(gap and gap:text():find("-- second", 1, true), "keep grouped captures spanning an entire query block")

  for trial = 1, 480 do
    local row = trial % 17 == 0 and position.logical_line_count(buffer)
      or (trial % 5 == 0 and #lines or pick(#lines))
    local column = pick(position.cursor_max_column(buffer, row))
    local cursor = { row, column }
    local source
    if trial % 4 == 0 then
      local other = { math.max(1, row - pick(5)), 1 }
      source = range.from_span_cells(buffer, cursor, other)
    elseif trial % 3 == 0 then
      source = range.empty(buffer, position.boundary_before_cell(buffer, cursor))
    else
      source = range.cursor_cell(buffer, cursor)
    end
    local has_tree = parser:tree_for_range(textobjects.cursor_range(buffer, source)) ~= nil
    for _, object in ipairs(objects) do
      for _, around in ipairs({ true, false }) do
        local name = object .. (around and ".around" or ".inside")
        local expected = has_tree and reference(captures[name], source) or nil
        local actual = scan.containing(source, object, around)
        assert(vim.deep_equal(actual, expected), ("contained %s at %s, EOL %s: expected %s, got %s")
          :format(name, vim.inspect(cursor), tostring(final_newline),
            expected and vim.inspect({ expected.anchor, expected.head }) or "nil",
            actual and vim.inspect({ actual.anchor, actual.head }) or "nil"))
        comparisons = comparisons + 1
      end
    end
  end
end

local function feed(keys)
  vim.api.nvim_feedkeys(vim.keycode(keys), "xt!", false)
end

local function expect_text(expected, command)
  assert(vim.deep_equal(helix.current_selection():texts(), { expected }),
    ("%s should select %s"):format(command, expected))
end

vim.bo.endofline = false
for trial = 1, 24 do
  helix.keep_primary_selection_or_cursor()
  local names = {}
  for i = 1, 4 + pick(18) do
    names[i] = ("item%d_%d"):format(trial, i)
  end
  local line = "return " .. table.concat(names, ", ")
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { line })
  local index = pick(#names - 2)
  local col = assert(line:find(names[index] .. ",", 1, true)) - 1
  vim.api.nvim_win_set_cursor(0, { 1, col })
  local count = pick(#names - index)

  feed(tostring(count) .. "]z")
  expect_text(names[index + count], "counted ]z")
  feed("<M-S-.>")
  expect_text(names[index], "reverse sibling repeat")
  feed("]Z")
  expect_text(names[#names], "]Z")
  feed("<M-S-.>")
  expect_text(names[1], "reverse sibling edge repeat")

  helix.keep_primary_selection_or_cursor()
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  local command = trial % 2 == 0 and "2gz" or "2gZ"
  feed(command)
  expect_text(trial % 2 == 0 and names[1] or names[#names], command)
end

-- Finish with an uncounted command so subsequent headless tests start at count one.
feed("h")
vim.cmd.tabclose({ bang = true })
print(("treesitter-textobjects-tests-ok (%d containment comparisons, 120 mapped syntax jumps)"):format(comparisons))
