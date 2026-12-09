local position = require("axelcool1234.helix.position")
local range = require("axelcool1234.helix.range")

local M = {}
local upper_bound = { bound = "upper" }
local multiline_atoms = {
  ["^"] = "%(^|\\n)@<=",
  ["$"] = "%($|\\n)@=",
  ["."] = "[^\\n]",
}

-- Vim's string matcher treats embedded newlines as ordinary characters. Give
-- the very-magic patterns used by the Helix commands buffer-style anchors and
-- dots, without rewriting escaped literals or characters inside a class.
local function multiline_pattern(pattern)
  local parts, in_class, class_start = {}, false, false
  local magic = "v"
  local index = 1
  while index <= #pattern do
    local char = pattern:sub(index, index)
    local next_char = pattern:sub(index + 1, index + 1)
    if char == "\\" then
      parts[#parts + 1] = pattern:sub(index, index + 1)
      if not in_class and next_char:match("^[vVmM]$") then magic = next_char end
      index = index + 2
    elseif in_class then
      -- POSIX character classes contain their own closing bracket.
      if char == "[" and (next_char == ":" or next_char == "." or next_char == "=") then
        local finish = pattern:find(next_char .. "]", index + 2, true)
        if finish then
          parts[#parts + 1] = pattern:sub(index, finish + 1)
          index = finish + 2
        else
          parts[#parts + 1] = char
          index = index + 1
        end
      else
        parts[#parts + 1] = char
        if char == "]" and not class_start then in_class = false end
        if char ~= "^" or not class_start then class_start = false end
        index = index + 1
      end
    else
      if magic == "v" and char == "[" then
        in_class, class_start = true, true
      end
      local replacement = magic == "v" and multiline_atoms[char]
      parts[#parts + 1] = replacement or char
      index = index + 1
    end
  end
  return table.concat(parts)
end

function M.prepare(compiled, raw)
  return {
    line = "\\v%(" .. compiled .. "\\v)%<",
    joined = "\\v%(" .. multiline_pattern(compiled) .. "\\v)%<",
    -- matchbufline treats NL in the buffer's NUL representation as a
    -- newline atom. These patterns need neither newline atoms nor escapes.
    line_local = not raw:find("[\\%%\n]"),
  }
end

local function region_for(buffer, entry, patterns)
  local from, to = entry:from(), entry:to()
  -- Complete edge lines preserve anchors and word-boundary context.
  local lines = vim.api.nvim_buf_get_lines(buffer, from.row - 1, to.row, false)
  local virtual_end = to.row > position.line_count(buffer)
  if virtual_end then
    lines[#lines + 1] = ""
  end
  local text = #lines == 1 and lines[1] or table.concat(lines, "\n")
  return {
    lines = lines,
    text = text,
    row = from.row,
    first = position.byte_col0_from_grapheme_col(lines[1], from.col + 1),
    last = position.byte_col0_from_grapheme_col(lines[#lines], to.col + 1),
    virtual_end = virtual_end,
    -- Vimscript receives a Lua string containing NUL as a Blob. For expressions
    -- that can cross a newline, native line matching is valid within one row.
    use_buffer_lines = (#lines == 1 or patterns.line_local) and text:find("\0", 1, true) ~= nil,
  }
end

local function clip_start(pattern, byte)
  return byte == 0 and pattern or "\\v%>" .. byte .. "c" .. pattern
end

local function clip_end(pattern, byte)
  -- The exclusive endpoint assertion lets greedy matches backtrack to the bound.
  return pattern .. (byte + 2) .. "c"
end

local function scan_rows(region, pattern, visit)
  for index, line in ipairs(region.lines) do
    local first = index == 1 and region.first or 0
    local last = index == #region.lines and region.last or #line
    local row = region.row + index - 1
    local virtual = region.virtual_end and index == #region.lines
    if visit(line, row, first, last, clip_end(pattern, last), virtual) then
      return true
    end
  end
  return false
end

local function match_line(buffer, row, pattern, byte, virtual)
  -- Keep the preceding text visible. The native start argument slices it off.
  local regexp = vim.regex(clip_start(pattern, byte))
  if virtual then
    return regexp:match_str("")
  end
  return regexp:match_line(buffer, row - 1)
end

local function append_matches(text, first, last, batch, find, append)
  local cursor, previous_end = first, nil
  if batch then
    -- The native batch stops at the first zero-width match.
    for _, match in ipairs(batch) do
      if match.text == "" then
        break
      end
      previous_end = match.byteidx + #match.text
      cursor = previous_end
      append(match.byteidx, previous_end)
    end
    if #batch == 0 or batch[#batch].text ~= "" then
      return
    end
  end

  while cursor <= last do
    local start_byte, end_byte = find(cursor)
    if not start_byte or start_byte < 0 or start_byte > last then break end
    -- Like Helix, skip an empty match immediately after a consuming match.
    if end_byte > start_byte or start_byte ~= previous_end then
      append(start_byte, end_byte)
      previous_end = end_byte
    end
    if end_byte > start_byte then
      cursor = end_byte
    else
      local col = position.grapheme_col_from_byte_col0(text, start_byte)
      cursor = position.byte_col0_from_grapheme_col(text, col + 1)
      if cursor <= start_byte then break end
    end
  end
end

local function joined_end(region)
  return #region.text - #region.lines[#region.lines] + region.last
end

function M.has_match(buffer, entry, patterns)
  local region = region_for(buffer, entry, patterns)
  if region.use_buffer_lines then
    return scan_rows(region, patterns.line, function(_, row, first, last, pattern, virtual)
      local start_byte = match_line(buffer, row, pattern, first, virtual)
      return start_byte ~= nil and start_byte <= last
    end)
  end

  local last = joined_end(region)
  -- A count of one preserves anchors and word boundaries before the start.
  local start_byte = vim.fn.match(region.text, clip_end(patterns.joined, last), region.first, 1)
  return start_byte >= 0 and start_byte <= last
end

function M.matches(buffer, entry, patterns)
  local region = region_for(buffer, entry, patterns)
  local found = {}
  if region.use_buffer_lines then
    -- matchbufline requires the actual buffer handle, even for the current buffer.
    local buffer_number = buffer == 0 and vim.api.nvim_get_current_buf() or buffer
    scan_rows(region, patterns.line, function(line, row, first, last, pattern, virtual)
      local batch = patterns.line_local and not virtual
        and vim.fn.matchbufline(buffer_number, clip_start(pattern, first), row, row) or nil
      append_matches(line, first, last, batch, function(cursor)
        return match_line(buffer, row, pattern, cursor, virtual)
      end, function(start_byte, end_byte)
        found[#found + 1] = range.from_byte_range(buffer, row - 1, start_byte, row - 1, end_byte)
      end)
    end)
    return found
  end

  local offsets, offset = {}, 0
  for index, line in ipairs(region.lines) do
    offsets[index] = offset
    offset = offset + #line + 1
  end
  local function byte_position(byte)
    local line = vim.list.bisect(offsets, byte, upper_bound) - 1
    return region.row + line - 2, byte - offsets[line]
  end

  local last = joined_end(region)
  local pattern = clip_end(patterns.joined, last)
  local batch = region.text ~= "" and vim.fn.matchstrlist({ region.text }, clip_start(pattern, region.first)) or nil
  append_matches(region.text, region.first, last, batch, function(cursor)
    local match = vim.fn.matchstrpos(region.text, pattern, cursor, 1)
    return match[2], match[3]
  end, function(start_byte, end_byte)
    local start_row, start_col = byte_position(start_byte)
    local end_row, end_col = byte_position(end_byte)
    found[#found + 1] = range.from_byte_range(buffer, start_row, start_col, end_row, end_col)
  end)
  return found
end

return M
