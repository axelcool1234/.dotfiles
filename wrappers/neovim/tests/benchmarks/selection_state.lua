require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")

local function median(label, setup, run)
  local samples = {}
  for trial = 1, 7 do
    setup()
    collectgarbage("collect")
    local start = vim.uv.hrtime()
    run()
    samples[trial] = (vim.uv.hrtime() - start) / 1e6
  end
  table.sort(samples)
  print(("%s: %.3f ms"):format(label, samples[4]))
end

local function setup()
  vim.cmd.enew({ bang = true })
  vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.fn["repeat"]({ "café é token" }, 500))
  helix.select_regex_matches("café")
  assert(helix.current_selection():len() == 500)
end

median("100 reads of 500 selections", setup, function()
  local selection
  for _ = 1, 100 do
    selection = helix.current_selection()
  end
  assert(selection:len() == 500 and selection:primary():text() == "café")
end)

median("100 primary reads with 500 selections", setup, function()
  local primary
  for _ = 1, 100 do
    primary = helix.primary_range()
  end
  assert(primary:text() == "café")
end)

local before, after
median("100 comparisons of 500 equal ranges", function()
  setup()
  before = helix.current_selection()
  after = helix.current_selection()
end, function()
  for _ = 1, 100 do
    assert(before:has_same_positions(after))
  end
end)

local echo = vim.api.nvim_echo
vim.api.nvim_echo = function() end
median("100 primary yanks with 500 selections", setup, function()
  for _ = 1, 100 do
    helix.yank_primary_selection("a")
  end
  assert(vim.deep_equal(helix.read_register("a"), { "café" }))
end)
vim.api.nvim_echo = echo

median("one read of 500 selections after a native edit", setup, function()
  vim.api.nvim_buf_set_text(0, 0, 0, 0, 0, { "界 " })
  local selection = helix.current_selection()
  assert(selection:len() == 500 and vim.deep_equal(selection:primary():cursor(), { 1, 6 }))
end)

median("five mapped motions across 500 selections", setup, function()
  vim.api.nvim_feedkeys("wewbe", "xt!", false)
  local selection = helix.current_selection()
  assert(selection:len() == 500 and selection:primary():text():find("token", 1, true))
end)

median("401l across 500 selections", function()
  vim.cmd.enew({ bang = true })
  local line = "A" .. ("é"):rep(400) .. "Z"
  vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.fn["repeat"]({ line }, 500))
  helix.select_regex_matches("^A")
  assert(helix.current_selection():len() == 500)
end, function()
  vim.api.nvim_feedkeys("401l", "xt!", false)
  local selection = helix.current_selection()
  assert(selection:len() == 500 and selection:primary():text() == "Z")
end)

median("g| across 500 selections", setup, function()
  vim.api.nvim_feedkeys("8g|", "xt!", false)
  local selection = helix.current_selection()
  assert(selection:len() == 500 and selection:primary():text() == "t")
end)

local preview = require("axelcool1234.helix.state").new({ refresh_statusline = function() end })
median("five preview refreshes with 500 ranges on one line", function()
  preview.forget_view(vim.api.nvim_get_current_win())
  vim.cmd.enew({ bang = true })
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { ("café é 👩‍💻 token "):rep(500) })
  helix.select_regex_matches("café")
  preview.set_preview_selection(helix.current_selection(), { sync_history = false })
  assert(preview.current_selection():len() == 500)
end, function()
  for _ = 1, 5 do
    preview.refresh_preview()
  end
end)
