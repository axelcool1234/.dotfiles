local position = require("axelcool1234.helix.position")

local M = {}

function M.category(grapheme)
  if not grapheme then
    return nil
  end
  if grapheme == "\n" then
    return "newline"
  end
  if grapheme == "\0" then
    return "symbol"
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

function M.motion(buffer, target, count)
  local backward = target == "prev_word_start" or target == "prev_long_word_start"
  local next_start = target == "next_word_start" or target == "next_long_word_start"
  local long = target:find("_long_", 1, true) ~= nil
  local step = backward and position.prev_pos or position.next_pos
  local delta = backward and -1 or 1
  local row, size, read
  local categories = {}

  local function load_row(next_row)
    if row ~= next_row then
      row = next_row
      size, read = position.line_graphemes(buffer, row)
    end
  end

  local function type_at(pos)
    load_row(pos[1])
    local cell = read(pos[2])
    if not cell then
      return position.is_newline_pos(buffer, pos) and "newline" or nil
    end
    local category = categories[cell]
    if not category then
      category = M.category(cell)
      if long and category == "punctuation" then
        category = "word"
      end
      categories[cell] = category
    end
    return category
  end

  local function next_character(pos)
    load_row(pos[1])
    local col = pos[2] + delta
    -- Use the cached size within a row. The position helpers handle newlines
    -- and EOF when stepping outside its physical text.
    local next_pos = col >= 1 and col <= size and pos[2] >= 1 and pos[2] <= size + 1
      and { row, col } or step(buffer, pos)
    if not position.cells_equal(next_pos, pos) then
      return next_pos, type_at(next_pos)
    end
  end

  local function reached_boundary(current_type, next_type)
    if current_type == next_type then
      return false
    end
    if next_type == "newline" then
      return true
    end
    if next_start then
      return next_type ~= "space"
    end
    return current_type ~= "space"
  end

  local function bounds(start_pos)
    local current = start_pos
    local current_type = type_at(current)
    local anchor
    for _ = 1, count do
      local next_pos, next_type = next_character(current)
      if not next_type then
        break
      end

      anchor = current
      -- Skip line breaks directly adjacent to the starting cursor.
      while next_type == "newline" do
        current, current_type = next_pos, next_type
        next_pos, next_type = next_character(current)
      end
      if not next_type then
        local edge = next_pos or current
        return edge, edge
      end

      -- A block cursor already at a boundary starts on the next cell.
      if not current_type or current_type == "newline" or reached_boundary(current_type, next_type) then
        anchor = next_pos
      end

      repeat
        current, current_type = next_pos, next_type
        next_pos, next_type = next_character(current)
      until not next_type or reached_boundary(current_type, next_type)
    end

    return anchor, current
  end

  return bounds, backward
end

return M
