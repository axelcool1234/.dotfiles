require("axelcool1234.remaps")
local helix = require("axelcool1234.helix")
local cache = require("gitsigns.cache").cache
local buffer = vim.api.nvim_get_current_buf()
local hunk_count = 3000
local hunks = {}
for i = 1, hunk_count do
  local row = (i - 1) * 3 + 2
  hunks[i] = {
    added = { start = row, count = 1, lines = { "changed" } },
    removed = { start = row, count = 1, lines = { "original" } },
    vend = row,
    type = "change",
  }
end
-- Seed the same completed diff for both versions. The preceding wrapper
-- calls the cache method, which takes a deep copy of the unstaged hunks.
cache[buffer] = {
  get_hunks = function(self)
    return vim.deepcopy(self.hunks)
  end,
}

local function measure(keys, count, selection_count)
  local inside = keys == "mag"
  cache[buffer].hunks = vim.list_slice(hunks, 1, count)
  local lines = {}
  for i = 1, count do
    lines[#lines + 1] = not inside and i <= selection_count and "MARK" or "context"
    lines[#lines + 1] = inside and i <= selection_count and "changed MARK" or "changed"
    lines[#lines + 1] = "context"
  end
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)

  local samples = {}
  for trial = 1, 7 do
    helix.select_whole_buffer()
    helix.select_regex_matches("MARK")
    assert(helix.current_selection():len() == selection_count)
    local start = vim.uv.hrtime()
    vim.api.nvim_feedkeys(keys, "xt!", false)
    samples[trial] = (vim.uv.hrtime() - start) / 1e6
    local current = helix.current_selection()
    assert(current:len() == selection_count)
    local expected = inside and "changed MARK\n" or "changed\n"
    for i, entry in ipairs(current.ranges) do
      assert(entry:text() == expected and entry:start_cell()[1] == hunks[i].added.start)
    end
  end
  table.sort(samples)
  print(("%s, %d selections, %d hunks: %.3f ms"):format(keys, selection_count, count, samples[4]))
end

measure("]g", hunk_count, 1)
measure("]g", hunk_count, 500)
measure("mag", 300, 100)
cache[buffer] = nil
