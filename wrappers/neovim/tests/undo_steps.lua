local undo_steps = require("axelcool1234.helix.undo_steps")

math.randomseed(48187)
local checked = 0
for _ = 1, 120 do
  local tree = { entries = {} }
  local transitions = {}
  local logical = { 0 }
  local seq = 0
  for _ = 1, math.random(3, 18) do
    local parent = seq
    local width = math.random(1, 4)
    local owned = math.random(2) == 1
    for offset = 1, width do
      local entry = { seq = seq + 1 }
      if math.random(3) == 1 then
        entry.alt = { { seq = seq + 2 } }
        transitions[seq + 2] = { parent_seq = parent }
        seq = seq + 2
        entry.seq = seq + 1
      end
      tree.entries[#tree.entries + 1] = entry
      seq = entry.seq
      if not owned or offset == width then
        logical[#logical + 1] = #tree.entries
      end
    end
    if owned then
      transitions[seq] = { parent_seq = parent }
    end
  end

  for start = 0, #tree.entries do
    tree.seq_cur = start == 0 and 0 or tree.entries[start].seq
    for _, direction in ipairs({ -1, 1 }) do
      local targets = {}
      for _, index in ipairs(logical) do
        if (index - start) * direction > 0 then
          targets[#targets + 1] = index
        end
      end
      for _, count in ipairs({ 1, 2, 5, #logical }) do
        local slot = direction == 1 and math.min(count, #targets) or math.max(#targets - count + 1, 1)
        local expected = math.abs((targets[slot] or start) - start)
        local actual = undo_steps.on_branch(tree, transitions, count, direction)
        assert(actual == expected, vim.inspect({ start = start, direction = direction, count = count, expected = expected, actual = actual }))
        checked = checked + 1
      end
    end
  end
end

local retained = { entries = { { seq = 6 }, { seq = 7 }, { seq = 8 } }, seq_cur = 8 }
assert(undo_steps.on_branch(retained, { [8] = { parent_seq = 5 } }, 1, -1) == 1,
  "a group whose parent was pruned should leave the retained revisions reachable")

print(("undo-steps-tests-ok (%d comparisons)"):format(checked))
