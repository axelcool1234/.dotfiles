local M = {}

-- Short rows are cheap to scan. Keep the queried offsets of one long string
-- so a new line or a buffer edit can discard the old index in one step.
local cache_min_bytes = 128
local counted_text, counted_graphemes = "", 0
local indexed_text
local byte_indices, grapheme_indices
local last_text, last_vimscript_text

local function vimscript_text(text)
  if text ~= last_text then
    -- getline() represents a buffer's NUL as NL. Match that byte-for-byte
    -- representation for Vimscript queries, which treat a Lua NUL as a Blob.
    last_text = text
    last_vimscript_text = text:find("\0", 1, true) and (text:gsub("%z", "\n")) or text
  end
  return last_vimscript_text
end

local function index_text(text)
  if text ~= indexed_text then
    indexed_text = text
    byte_indices, grapheme_indices = {}, {}
  end
end

function M.count(text)
  if text ~= counted_text then
    counted_graphemes = vim.fn.strchars(vimscript_text(text), true)
    counted_text = text
  end
  return counted_graphemes
end

function M.byte_col0(text, col)
  if col <= 1 then
    return 0
  end
  if #text < cache_min_bytes then
    local byte = vim.fn.byteidx(vimscript_text(text), col - 1)
    return byte < 0 and #text or byte
  end

  index_text(text)
  local byte = byte_indices[col]
  if byte == nil then
    byte = vim.fn.byteidx(vimscript_text(text), col - 1)
    if byte < 0 then
      byte = #text
    else
      -- Only a real boundary gives an inverse lookup. An out-of-range
      -- column also returns #text, but its inverse is the actual end column.
      grapheme_indices[byte] = col
    end
    byte_indices[col] = byte
  end
  return byte
end

function M.col_from_byte(text, byte_col0)
  local byte = math.max(0, math.min(byte_col0, #text))
  if #text < cache_min_bytes then
    return vim.fn.charidx(vimscript_text(text), byte) + 1
  end

  index_text(text)
  local col = grapheme_indices[byte]
  if col == nil then
    col = vim.fn.charidx(vimscript_text(text), byte) + 1
    grapheme_indices[byte] = col
  end
  return col
end

function M.slice(text, start_col, end_col)
  local start_index = math.max(start_col - 1, 0)
  local length = math.max(end_col - start_col + 1, 0)
  if vimscript_text(text) ~= text then
    local first = M.byte_col0(text, start_index + 1)
    local finish = M.byte_col0(text, start_index + length + 1)
    return text:sub(first + 1, finish)
  end
  return vim.fn.strcharpart(text, start_index, length, true)
end

function M.suffix(text, start_col)
  local total = M.count(text)
  if start_col > total then
    return ""
  end
  return M.slice(text, start_col, total)
end

function M.at(text, col)
  if col < 1 or col > M.count(text) then
    return nil
  end
  return M.slice(text, col, col)
end

function M.display_width(text, count)
  local native_text = vimscript_text(text)
  if count then
    native_text = native_text:sub(1, M.byte_col0(text, count + 1))
  end
  return vim.fn.strdisplaywidth(native_text)
end

function M.scalar_byte_starts(text)
  return vim.str_utf_pos(vimscript_text(text))
end

function M.reader(text)
  local count = M.count(text)
  local reads = 0
  local chunk_size = 128
  local first, base, starts
  return count, function(col)
    if col < 1 or col > count then
      return nil
    end
    if #text == count then
      return text:sub(col, col)
    end
    reads = reads + 1
    if #text < cache_min_bytes or count < 64 or reads < 16 then
      return M.slice(text, col, col)
    end

    -- Index a bounded span so a short motion on a very long line does not
    -- need to enumerate every grapheme.
    local chunk_first = col - (col - 1) % chunk_size
    if chunk_first ~= first then
      if first and chunk_first == first + chunk_size then
        base = base + starts[#starts] - 1
      else
        base = M.byte_col0(text, chunk_first)
      end
      first = chunk_first
      local length = math.min(chunk_size, count - first + 1)
      local last = first + length
      index_text(text)
      local finish = byte_indices[last]
      local native_text = vimscript_text(text)
      local chunk
      if finish then
        chunk = native_text:sub(base + 1, finish)
      else
        chunk = vim.fn.strpart(native_text, base, length, true)
        finish = base + #chunk
        byte_indices[last], grapheme_indices[finish] = finish, last
      end
      starts = vim.str_utf_pos(chunk)
      if #starts ~= length then
        local byte = 0
        starts = {}
        for index = 1, length do
          starts[index] = byte + 1
          byte = byte + #vim.fn.strpart(chunk, byte, 1, true)
        end
      end
      starts[length + 1] = #chunk + 1
    end
    local index = col - first + 1
    return text:sub(base + starts[index], base + starts[index + 1] - 1)
  end
end

-- Resolve ascending byte offsets in one pass when codepoints are grapheme cells.
function M.byte_scan(text)
  local starts = M.scalar_byte_starts(text)
  if #starts ~= M.count(text) then
    return
  end

  starts[#starts + 1] = #text + 1
  local col = 1
  return function(byte_col0)
    local next_start = starts[col + 1]
    while next_start and byte_col0 >= next_start - 1 do
      col = col + 1
      next_start = starts[col + 1]
    end
    return col, next_start and text:sub(starts[col], next_start - 1)
  end
end

return M
