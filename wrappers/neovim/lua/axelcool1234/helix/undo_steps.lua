local M = {}

function M.on_branch(tree, transitions, count, direction)
  -- The top-level entries are on the active branch. Alternate branches
  -- hang off those entries and must never contribute to this step count.
  local positions = { [0] = 0 }
  for index, entry in ipairs(tree.entries) do
    positions[entry.seq] = index
  end

  local intermediate = {}
  for seq, transition in pairs(transitions) do
    local first = positions[transition.parent_seq]
    local last = positions[seq]
    if first and last then
      for index = first + 1, last - 1 do
        intermediate[index] = true
      end
    end
  end

  local start = positions[tree.seq_cur] or 0
  local index = start
  local limit = direction < 0 and 0 or #tree.entries
  while count > 0 and index ~= limit do
    index = index + direction
    if not intermediate[index] then
      count = count - 1
    end
  end
  return math.abs(index - start)
end

function M.count(transitions, count, direction)
  for seq, transition in pairs(transitions) do
    -- A gap can be either a branch or a multi-phase change. Inspect the
    -- native branch only when it could affect the requested step count.
    if seq > transition.parent_seq + 1 then
      return M.on_branch(vim.fn.undotree(), transitions, count, direction)
    end
  end
  return count
end

return M
