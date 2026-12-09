local position = require("axelcool1234.helix.position")
local range = require("axelcool1234.helix.range")
local selection = require("axelcool1234.helix.selection")
local jumplist = require("axelcool1234.helix.jumplist")
local buffer = vim.api.nvim_get_current_buf()
local entry_limit = 200

local function snapshot(first_row, range_count)
  local ranges = {}
  for row = first_row, first_row + range_count - 1 do
    ranges[#ranges + 1] = range.from_boundaries(buffer, position.boundary(row, 0), position.boundary(row, 5))
  end
  return { buffer = buffer, selection = selection.new(buffer, ranges, 1), had_preview = range_count > 1 }
end

local function median_ms(trials, work, cleanup)
  local samples = {}
  for trial = 1, trials do
    local before = vim.uv.hrtime()
    work(trial)
    samples[trial] = (vim.uv.hrtime() - before) / 1e6
    if cleanup then
      cleanup()
    end
  end
  table.sort(samples)
  return samples[math.ceil(trials / 2)]
end

vim.api.nvim_buf_set_lines(buffer, 0, -1, false, vim.fn["repeat"]({ "alpha é 👩‍💻 context" }, 250))
for _, range_count in ipairs({ 1, 24 }) do
  local live = snapshot(entry_limit + 20, range_count)
  local jumps = jumplist.new({
    capture = function()
      return live
    end,
    restore = function(restored)
      live = restored
    end,
  })
  collectgarbage("collect")
  local initial_heap = collectgarbage("count")
  for row = 1, entry_limit do
    assert(jumps.push_snapshot(snapshot(row, range_count), "fixture"))
  end
  collectgarbage("collect")
  local retained_heap = collectgarbage("count") - initial_heap
  local push = median_ms(11, function(trial)
    assert(jumps.push_snapshot(snapshot(entry_limit + trial, range_count), "extra"))
  end)
  assert(jumps.jump_backward() and jumps.jump_forward())
  local move = median_ms(11, function()
    assert(jumps.jump_backward() and jumps.jump_forward())
  end)
  local list = median_ms(5, function()
    assert(#jumps.items() == entry_limit)
  end)
  local source = vim.api.nvim_get_current_win()
  local clone = median_ms(7, function()
    assert(jumps.clone_view(source, 1))
  end, function()
    jumps.remove_view(1)
  end)
  print(("%d jumps, %d ranges each: push %.2f ms, back+forward %.2f ms, list %.2f ms, clone %.2f ms, Lua heap %.0f KiB")
    :format(entry_limit, range_count, push, move, list, clone, retained_heap))
  local insert = median_ms(101, function()
    vim.api.nvim_buf_set_text(buffer, 249, 0, 249, 0, { "x" })
  end, function()
    vim.api.nvim_buf_set_text(buffer, 249, 0, 249, 1, { "" })
  end)
  local replacement = median_ms(101, function(trial)
    vim.api.nvim_buf_set_text(buffer, 199, 0, 199, 5, { trial % 2 == 0 and "alpha" or "ALPHA" })
  end)
  assert(vim.api.nvim_buf_get_lines(buffer, 199, 200, true)[1] == "ALPHA é 👩‍💻 context")
  print(("%d jumps, %d ranges each: unrelated insert %.3f ms, saved range replacement %.3f ms")
    :format(entry_limit, range_count, insert, replacement))
  jumps.remove_view(vim.api.nvim_get_current_win())
end
