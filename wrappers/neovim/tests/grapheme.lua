local grapheme = require("axelcool1234.helix.grapheme")

local fragments = {
  "a", "α", "中", "é", "́", "👩‍💻", "👍🏽", "🇺🇸", "🇺", "🇸",
  "ᄀ", "ᅡ", "؀", "️", "\t", "\r", "\n", "\0", "\255", "\128", "\194",
}

local function check(text, col, byte)
  local native_text = (text:gsub("%z", "\n"))
  local expected_byte = col <= 1 and 0 or vim.fn.byteidx(native_text, col - 1)
  if expected_byte < 0 then
    expected_byte = #text
  end
  local expected_col = vim.fn.charidx(native_text, math.max(0, math.min(byte, #text))) + 1
  assert(grapheme.byte_col0(text, col) == expected_byte, "byte offset must match byteidx()")
  assert(grapheme.col_from_byte(text, byte) == expected_col, "column must match charidx()")
  local prefix = vim.fn.strcharpart(native_text, 0, math.max(0, col), true)
  assert(grapheme.display_width(text, col) == vim.fn.strdisplaywidth(prefix),
    "display width must measure the same prefix as strcharpart()")
end

local scanned = 0
local function check_scan(text)
  local scan = grapheme.byte_scan(text)
  if not scan then
    return
  end
  local native_text = (text:gsub("%z", "\n"))
  for byte = 0, #text do
    local col, cell = scan(byte)
    assert(col == vim.fn.charidx(native_text, byte) + 1, ("scan column must match charidx() at byte %d in %q"):format(byte, text))
    assert(cell == grapheme.at(text, col), ("scan cell must match strcharpart() at byte %d in %q"):format(byte, text))
    scanned = scanned + 1
  end
end

local function check_reader(text)
  local native_text = (text:gsub("%z", "\n"))
  local count, read = grapheme.reader(text)
  local expected = vim.fn.strchars(native_text, true)
  assert(count == expected and read(0) == nil and read(expected + 1) == nil)
  for _, direction in ipairs({ 1, -1 }) do
    for col = direction == 1 and 1 or expected, direction == 1 and expected or 1, direction do
      local byte = vim.fn.byteidx(native_text, col - 1)
      local next_byte = vim.fn.byteidx(native_text, col)
      assert(read(col) == text:sub(byte + 1, next_byte),
        ("grapheme reader cell %d differs from byteidx() for %q"):format(col, text))
    end
  end
end

math.randomseed(42671)
for trial = 1, 240 do
  local parts = {}
  local length = trial % 3 == 0 and math.random(0, 14) or math.random(60, 160)
  for index = 1, length do
    parts[index] = fragments[math.random(#fragments)]
  end
  local text = table.concat(parts)
  local count = vim.fn.strchars((text:gsub("%z", "\n")), true)
  assert(grapheme.count(text) == count, "count must match strchars()")
  check(text, count + 4, #text)
  for _ = 1, 32 do
    local col, byte = math.random(-2, count + 4), math.random(-2, #text + 4)
    check(text, col, byte)
    check(text, col, byte)
  end
  check("é" .. text, count, #text)
  check(text, count + 1, #text)
  check_scan(text)
  check_reader(text)
end

local single_codepoints = { "a", "é", "中", "\t", "\n", "\0", "🙂", "\255" }
for _ = 1, 120 do
  local parts = {}
  for index = 1, math.random(32, 120) do
    parts[index] = single_codepoints[math.random(#single_codepoints)]
  end
  local text = table.concat(parts)
  check_scan(text)
  check_reader(text)
end

check_reader(("a\0\t\255"):rep(71))
check_reader(("éα界"):rep(150))
check_reader(("\0é👩‍💻\t́🇺🇸"):rep(65))

assert(scanned > 10000, "exercise the byte scanner on dense fixtures")
assert(grapheme.byte_scan("x\t́👩‍💻") == nil, "use the grapheme fallback for a multi-codepoint cell")
local nul = "a\0é\tz"
vim.api.nvim_buf_set_lines(0, 0, -1, false, { nul })
assert(grapheme.at(nul, 2) == "\0", "the second cell should contain the actual NUL byte")
assert(grapheme.slice(nul, 2, 3) == "\0é", "slicing should preserve NUL and the adjacent cluster")
assert(grapheme.suffix(nul, 2) == "\0é\tz", "a suffix should keep its original NUL byte")
assert(grapheme.display_width(nul) == vim.fn.strdisplaywidth(vim.fn.getline(1)), "buffer and string widths should agree")
print(("grapheme-tests-ok (%d scanned byte offsets)"):format(scanned))
