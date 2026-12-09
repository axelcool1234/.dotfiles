local position = require("axelcool1234.helix.position")
local range_module = require("axelcool1234.helix.range")
local regex_match = require("axelcool1234.helix.regex_match")
local selection_module = require("axelcool1234.helix.selection")

local M = {}
function M.compile(pattern)
  local compiled = pattern
  if vim.o.ignorecase then
    if vim.o.smartcase and pattern:find("[A-Z]") then
      compiled = "\\C" .. compiled
    else
      compiled = "\\c" .. compiled
    end
  end
  compiled = "\\v" .. compiled

  return compiled
end

function M.validate(pattern)
  local compiled = M.compile(pattern)
  vim.regex(compiled)
  return compiled
end

function M.prompt(prompt)
  local pattern = vim.fn.input(prompt .. ": ")
  if pattern == "" then
    return nil
  end

  local ok, err = pcall(M.validate, pattern)
  if not ok then
    vim.notify(err, vim.log.levels.ERROR)
    return nil
  end

  return pattern
end

function M.filter(source, pattern, keep)
  local patterns = regex_match.prepare(M.compile(pattern), pattern)
  return source:filter(function(entry)
    return regex_match.has_match(source.buffer, entry, patterns) == keep
  end)
end

function M.select(source, pattern)
  local patterns = regex_match.prepare(M.compile(pattern), pattern)
  local entries = {}
  for _, entry in ipairs(source.ranges) do
    local finish = entry:to()
    for _, match in ipairs(regex_match.matches(source.buffer, entry, patterns)) do
      -- An empty match at the exclusive end lies outside the source.
      if not (match:is_empty() and position.boundaries_equal(match:from(), finish)) then
        entries[#entries + 1] = match
      end
    end
  end
  if #entries > 0 then
    return selection_module.new(source.buffer, entries)
  end
end

function M.split(source, pattern)
  local patterns = regex_match.prepare(M.compile(pattern), pattern)
  local buffer = source.buffer
  local entries = {}
  local primary
  for index, entry in ipairs(source.ranges) do
    local first_piece = #entries + 1
    local delimiters = not entry:is_empty() and regex_match.matches(buffer, entry, patterns) or {}
    if #delimiters == 0 then
      entries[first_piece] = entry
    else
      local cursor, finish = entry:from(), entry:to()
      local backward = entry:direction() < 0
      local function append(from, to)
        local piece
        if position.boundaries_equal(from, to) then
          piece = range_module.empty(buffer, from)
        elseif backward then
          piece = range_module.from_boundaries(buffer, to, from)
        else
          piece = range_module.from_boundaries(buffer, from, to)
        end
        entries[#entries + 1] = piece
      end

      for _, delimiter in ipairs(delimiters) do
        local start = delimiter:from()
        if not delimiter:is_empty() or not position.boundaries_equal(cursor, start) then
          append(cursor, start)
        end
        cursor = delimiter:to()
      end
      if position.compare_boundaries(cursor, finish) < 0 then
        append(cursor, finish)
      end
    end
    if index == source.primary_index then
      primary = entries[first_piece]
    end
  end
  if #entries > 0 then
    return selection_module.new(buffer, entries, 1, primary)
  end
end

local function echo_selection_message(message)
  vim.api.nvim_echo({ { message, "WarningMsg" } }, false, {})
end

function M.new(opts)
  local state, registers, search = opts.state, opts.registers, opts.search
  local commands = {}

  function commands.filter(keep_matches)
    local before = opts.capture()
    local pattern = M.prompt(keep_matches and "keep" or "remove")
    local source = pattern and state.preview_selection()
    if not source then
      return
    end

    opts.push_snapshot(before, keep_matches and "keep-selections" or "remove-selections")
    local kept = M.filter(source, pattern, keep_matches)
    if not kept then
      echo_selection_message("no selections remaining")
      return
    end

    state.set_preview_selection(kept)
  end

  function commands.select(pattern)
    local prompted = pattern == nil
    local before = prompted and opts.capture() or nil
    local register_name = search.resolve_register("/")
    pattern = pattern or M.prompt("select")
    if not pattern or not search.set_register(register_name, pattern) then
      return
    end

    if prompted then
      opts.push_snapshot(before, "select-regex")
    end
    local source = state.preview_selection()
    if not source then
      local buffer = vim.api.nvim_get_current_buf()
      source = selection_module.single(buffer, range_module.full_lines(buffer, 1, position.line_count(buffer)))
    end

    local matches = M.select(source, pattern)
    if not matches then
      echo_selection_message("nothing selected")
      return
    end

    state.set_preview_selection(matches)
    state.exit_extend_mode()
  end

  function commands.split(pattern)
    local prompted = pattern == nil
    local before = prompted and opts.capture() or nil
    if prompted then
      registers.take_selected()
      pattern = M.prompt("split")
    end
    if not pattern then
      return
    end

    if prompted then
      opts.push_snapshot(before, "split-selection")
    end
    local pieces = M.split(state.current_selection(), pattern)
    if pieces then
      state.set_preview_selection(pieces)
    else
      state.clear_preview()
    end
  end

  return commands
end

return M
