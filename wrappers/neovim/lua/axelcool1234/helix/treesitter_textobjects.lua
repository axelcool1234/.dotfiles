local position = require("axelcool1234.helix.position")
local range = require("axelcool1234.helix.range")

local M = {}
local queries = {}
local inside_suffixes = { ".inside", ".inner" }
local around_suffixes = { ".around", ".outer" }
local movement_suffixes = { ".movement", ".around", ".inside", ".outer" }
local after_start = { key = "start", bound = "upper" }
local before_end = { key = "finish" }
local containment_block_rows = 64

local function read_query(path, seen)
  if seen[path] then
    return ""
  end
  seen[path] = true
  local result = {}
  local query_root = vim.fs.dirname(vim.fs.dirname(path))
  for _, line in ipairs(vim.fn.readfile(path)) do
    local inherits = line:match("^%s*;%s*inherits:%s*(.+)%s*$")
    if inherits then
      for lang in inherits:gmatch("[^,%s]+") do
        local inherited = vim.fs.joinpath(query_root, lang, "textobjects.scm")
        if vim.fn.filereadable(inherited) == 1 then
          result[#result + 1] = read_query(inherited, seen)
        end
      end
    else
      result[#result + 1] = line
    end
  end
  return table.concat(result, "\n")
end

local function textobject_query(lang)
  if queries[lang] then
    return queries[lang]
  end
  local query
  local runtime = vim.g.helix_query_runtime or vim.env.NVIM_HELIX_QUERY_RUNTIME
  local path = runtime and vim.fs.joinpath(runtime, lang, "textobjects.scm")
  if path and vim.fn.filereadable(path) == 1 then
    local ok, parsed = pcall(vim.treesitter.query.parse, lang, read_query(path, {}))
    query = ok and parsed or nil
  end
  if not query then
    local ok, parsed = pcall(vim.treesitter.query.get, lang, "textobjects")
    query = ok and parsed or nil
  end
  local captures = {}
  for id, name in ipairs(query and query.captures or {}) do
    captures[name] = id
  end
  local loaded = { query = query, captures = captures }
  queries[lang] = loaded
  return loaded
end

function M.cursor_range(buffer, entry)
  local row, col = unpack(entry:cursor())
  local line = position.line_text(buffer, row)
  local first = position.byte_col0_from_grapheme_col(line, col)
  local last = position.byte_col0_from_grapheme_col(line, col + 1)
  return { row - 1, first, row - 1, last }
end

function M.language_at(buffer, coordinates, parser)
  parser = parser or vim.treesitter.get_parser(buffer, nil, { error = false })
  if not parser then
    return
  end
  parser:parse(coordinates)
  local ok, layer = pcall(parser.language_for_range, parser, coordinates)
  return ok and layer or nil
end

function M.context_for_entry(buffer, entry)
  local coordinates = M.cursor_range(buffer, entry)
  local layer = M.language_at(buffer, coordinates)
  local tree = layer and layer:tree_for_range(coordinates)
  if tree then
    return { language_tree = layer, tree = tree, coordinates = coordinates }
  end
end

function M.new(buffer)
  local parser = vim.treesitter.get_parser(buffer, nil, { error = false })
  if not parser then
    return
  end

  local scan = {}
  local trees = {}

  local function regions_at(coordinates, object, suffixes, row)
    local layer = M.language_at(buffer, coordinates, parser)
    local tree = layer and layer:tree_for_range(coordinates)
    if not tree then
      return
    end

    local loaded = textobject_query(layer:lang())
    local id
    for _, suffix in ipairs(suffixes) do
      id = loaded.captures[object .. suffix]
      if id then
        break
      end
    end
    if not id then
      return
    end

    local by_capture = trees[tree]
    if not by_capture then
      by_capture = {}
      trees[tree] = by_capture
    end
    local blocks = by_capture[id]
    if not blocks then
      blocks = {}
      by_capture[id] = blocks
    end
    local block = row and row - row % containment_block_rows or -1
    if not blocks[block] then
      local regions = {}
      -- A containment query needs matches crossing the source row. Include
      -- the previous row for an empty capture expanded at a newline.
      local first = math.max(0, block - 1)
      local last = block >= 0 and block + containment_block_rows or -1
      for _, match in loaded.query:iter_matches(tree:root(), buffer, first, last) do
        local nodes = match[id]
        if nodes and #nodes > 0 then
          local sr, sc, first_byte = nodes[1]:start()
          local er, ec, last_byte = nodes[#nodes]:end_()
          regions[#regions + 1] = {
            coords = { sr, sc, er, ec },
            start = first_byte,
            finish = last_byte,
          }
        end
      end
      blocks[block] = { regions = regions }
    end
    return blocks[block]
  end

  local function materialize(region)
    if not region.range then
      local selected = range.from_byte_range(buffer, unpack(region.coords))
      if selected:is_empty() then
        local cell = selected:cursor()
        selected = range.from_span_cells(buffer, cell, cell)
      end
      region.range = selected
    end
    return region.range
  end

  function scan.containing(entry, object, around)
    local from, to = entry:from(), entry:to()
    local captures = regions_at(M.cursor_range(buffer, entry), object, around and around_suffixes or inside_suffixes, from.row - 1)
    if not captures then
      return
    end

    local best
    for _, region in ipairs(captures.regions) do
      -- Compare logical boundaries so captures starting inside a grapheme
      -- cover the same cell as the rendered selection.
      local selected = materialize(region)
      if position.compare_boundaries(selected.anchor, from) <= 0
        and position.compare_boundaries(selected.head, to) >= 0
        and (not best or region.finish - region.start < best.finish - best.start) then
        best = region
      end
    end
    return best and best.range
  end

  local function order_regions(captures, forward)
    local order = forward and "forward" or "backward"
    if not captures[order] then
      local entries = vim.list_slice(captures.regions)
      if forward then
        table.sort(entries, function(a, b)
          if a.start == b.start then
            return a.finish > b.finish
          end
          return a.start < b.start
        end)
      else
        table.sort(entries, function(a, b)
          if a.finish == b.finish then
            return a.start > b.start
          end
          return a.finish < b.finish
        end)
      end
      captures[order] = entries
    end
    return captures[order]
  end

  function scan.jump(entry, object, direction, count)
    local forward = direction == "forward"
    for _ = 1, count do
      local coordinates = M.cursor_range(buffer, entry)
      local captures = regions_at(coordinates, object, movement_suffixes)
      if not captures then
        break
      end
      local entries = order_regions(captures, forward)
      local cursor = vim.api.nvim_buf_get_offset(buffer, coordinates[1]) + coordinates[2]
      local index = forward and vim.list.bisect(entries, { start = cursor }, after_start)
        or vim.list.bisect(entries, { finish = cursor }, before_end) - 1
      local region = entries[index]
      if not region then
        break
      end
      local selected = materialize(region)
      entry = forward and selected or selected:reversed()
    end
    return entry
  end

  return scan
end

return M
