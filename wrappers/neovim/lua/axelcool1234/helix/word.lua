local M = {}

function M.category(grapheme)
  if not grapheme then
    return nil
  end
  if grapheme == "\n" then
    return "newline"
  end

  local class = vim.fn.charclass(grapheme)
  if class == 0 then
    return "space"
  end
  if class == 2 or class > 3 then
    return "word"
  end
  if class == 1 then
    return "punctuation"
  end
  -- Class 3 includes emoji and symbols such as ✝.
  return "symbol"
end

return M
