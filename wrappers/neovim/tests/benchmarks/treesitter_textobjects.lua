require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")
local buffer = vim.api.nvim_get_current_buf()

local function measure(label, keys, setup, verify)
  local samples = {}
  for trial = 1, 7 do
    setup()
    local start = vim.uv.hrtime()
    vim.api.nvim_feedkeys(vim.keycode(keys), "xt!", false)
    samples[trial] = (vim.uv.hrtime() - start) / 1e6
    verify(helix.current_selection())
  end
  table.sort(samples)
  print(("%s: %.3f ms"):format(label, samples[4]))
end

local function_count = tonumber(arg[1]) or 480
local selected_count = tonumber(arg[2]) or 120
assert(selected_count >= 2 and function_count > selected_count + 10)
local lines = { "-- navigation fixture" }
for i = 1, function_count do
  lines[#lines + 1] = ("local function fn%d()"):format(i)
  local name = i <= selected_count and ("MARK%d"):format(i) or "value"
  lines[#lines + 1] = ("  local %s = 'é'"):format(name)
  lines[#lines + 1] = "end"
  lines[#lines + 1] = ""
end
vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
vim.bo[buffer].filetype = "lua"
assert(vim.treesitter.get_parser(buffer)):parse(true)

local function select_markers()
  helix.select_whole_buffer()
  helix.select_regex_matches("MARK[0-9]+")
  assert(helix.current_selection():len() == selected_count)
end

local function assert_functions(selection, count, delta)
  assert(selection:len() == count)
  for i, entry in ipairs(selection.ranges) do
    assert(entry:text():find(("local function fn%d()"):format(i + delta), 1, true) == 1)
  end
end

local function start_before_functions()
  helix.select_whole_buffer()
  helix.select_regex_matches("^-- navigation fixture")
end

measure(("]f, one selection and %d functions"):format(function_count), "]f", start_before_functions, function(selection)
  assert_functions(selection, 1, 0)
end)
measure(("]f, %d selections and %d functions"):format(selected_count, function_count), "]f", select_markers, function(selection)
  assert_functions(selection, selected_count, 1)
end)
local middle = math.floor(selected_count / 2)
measure(("maf, one selection and %d functions"):format(function_count), "maf", function()
  helix.select_whole_buffer()
  helix.select_regex_matches(("MARK%d ="):format(middle))
end, function(selection)
  assert_functions(selection, 1, middle - 1)
end)
measure(("maf, %d selections and %d functions"):format(selected_count, function_count), "maf", select_markers, function(selection)
  assert_functions(selection, selected_count, 0)
end)
measure(("]Z, %d function siblings"):format(function_count), "]Z", start_before_functions, function(selection)
  assert_functions(selection, 1, function_count - 1)
end)
measure(("10 repeat steps, %d functions"):format(function_count), "10<M-.>", function()
  start_before_functions()
  vim.api.nvim_feedkeys("]f", "xt!", false)
  assert_functions(helix.current_selection(), 1, 0)
end, function(selection)
  assert_functions(selection, 1, 10)
end)
