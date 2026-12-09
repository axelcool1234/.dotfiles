local range_module = require("axelcool1234.helix.range")
local transaction_module = require("axelcool1234.helix.transaction")
local treesitter = require("axelcool1234.helix.treesitter_textobjects")

local M = {}

local function parse_commentstring(commentstring)
  if type(commentstring) ~= "string" or commentstring == "" then
    return nil
  end

  local marker = commentstring:find("%s", 1, true)
  if not marker then
    return nil
  end

  return commentstring:sub(1, marker - 1), commentstring:sub(marker + 2)
end

local function parse_block_comment_tokens(comments)
  if type(comments) ~= "string" or comments == "" then
    return nil
  end

  local start_token, use_for_open, fallback
  for _, part in ipairs(vim.split(comments, ",", { plain = true, trimempty = true })) do
    local flags, text = part:match("^([^:]+):(.*)$")
    if flags and text then
      if flags:sub(1, 1) == "s" then
        start_token = text
        use_for_open = not flags:find("O", 1, true)
      elseif start_token and flags:sub(1, 1) == "e" then
        if use_for_open then
          return start_token, text
        end
        fallback = fallback or { start_token, text }
        start_token = nil
      end
    end
  end

  if fallback then
    return unpack(fallback)
  end
end

local function comment_options(selection)
  local buffer = selection.buffer
  local parser = vim.treesitter.get_parser(buffer, nil, { error = false })
  if parser then
    local coordinates = treesitter.cursor_range(buffer, selection:primary())
    local layer = treesitter.language_at(buffer, coordinates, parser)
    -- Use filetype defaults only for injections. The host can have local overrides.
    while layer and layer ~= parser do
      for _, filetype in ipairs(vim.treesitter.language.get_filetypes(layer:lang())) do
        local commentstring = vim.filetype.get_option(filetype, "commentstring")
        if parse_commentstring(commentstring) then
          return commentstring, vim.filetype.get_option(filetype, "comments")
        end
      end
      layer = layer:parent()
    end
  end
  return vim.bo[buffer].commentstring, vim.bo[buffer].comments
end

function M.line_tokens(buffer)
  local tokens = {}
  local seen = {}
  local function add(token)
    token = token and vim.trim(token) or nil
    if token and token ~= "" and not seen[token] then
      seen[token] = true
      tokens[#tokens + 1] = token
    end
  end

  add(parse_commentstring(vim.bo[buffer].commentstring))
  for _, part in ipairs(vim.split(vim.bo[buffer].comments or "", ",", { plain = true, trimempty = true })) do
    local flags, token = part:match("^([^:]*):(.*)$")
    if flags and token and flags:sub(1, 1) ~= "s" and flags:sub(1, 1) ~= "m" and flags:sub(1, 2) ~= "ex" then
      add(token)
    end
  end

  table.sort(tokens, function(left, right)
    return #left > #right
  end)
  return tokens
end

function M.match_line_token(content, tokens)
  for _, token in ipairs(tokens) do
    if vim.startswith(content, token) then
      return token
    end
  end
  return nil
end

local function toggle_lines(selection, commentstring)
  local buffer = selection.buffer
  local prefix, suffix = parse_commentstring(commentstring)
  if not prefix then
    vim.notify("commentstring is not available in current buffer", vim.log.levels.WARN)
    return
  end

  local lines = {}
  local all_commented = true
  for _, span in ipairs(range_module.line_ranges(selection.ranges)) do
    for index, line in ipairs(vim.api.nvim_buf_get_lines(buffer, span.start_row - 1, span.end_row, false)) do
      local indent = #line:match("^%s*")
      if indent < #line then
        lines[#lines + 1] = { row = span.start_row + index - 2, indent = indent, length = #line }
        if all_commented then
          local content = line:sub(indent + 1)
          all_commented = #content >= #prefix + #suffix
            and vim.startswith(content, prefix) and vim.endswith(content, suffix)
        end
      end
    end
  end

  if #lines == 0 then
    return selection, false
  end
  local edit = transaction_module.new(buffer):track_selection(selection, { affinity = "after" })
  local prefix_width = all_commented and #prefix or 0
  local suffix_width = all_commented and #suffix or 0
  local prefix_text = all_commented and "" or prefix
  local suffix_text = all_commented and "" or suffix
  for _, line in ipairs(lines) do
    edit:replace_bytes(line.row, line.indent, line.row, line.indent + prefix_width, prefix_text)
    if suffix ~= "" then
      edit:replace_bytes(line.row, line.length - suffix_width, line.row, line.length, suffix_text)
    end
  end

  return edit:apply().selection, true
end

function M.toggle_lines(selection)
  return toggle_lines(selection, (comment_options(selection)))
end

local function has_block_tokens(buffer, from_row, from_col, to_row, to_col, prefix, suffix)
  if from_col < #prefix then
    return false
  end
  local opening = vim.api.nvim_buf_get_text(buffer, from_row, from_col - #prefix, from_row, from_col, {})
  if opening[1] ~= prefix then
    return false
  end
  local closing = vim.api.nvim_buf_get_text(buffer, to_row, to_col, to_row, to_col + #suffix, {})
  return closing[1] == suffix
end

function M.toggle_blocks(selection)
  local buffer = selection.buffer
  local commentstring, comments = comment_options(selection)
  local prefix, suffix = parse_block_comment_tokens(comments)
  if not prefix then
    if parse_commentstring(commentstring) then
      return toggle_lines(selection, commentstring)
    end
    vim.notify("block comment tokens are not available in current buffer", vim.log.levels.WARN)
    return
  end

  local bounds = {}
  local all_commented = true
  for index, range in ipairs(selection.ranges) do
    local from_row, from_col, to_row, to_col = range:byte_range()
    bounds[index] = { from_row, from_col, to_row, to_col }
    if all_commented then
      all_commented = has_block_tokens(buffer, from_row, from_col, to_row, to_col, prefix, suffix)
    end
  end

  local edit = transaction_module.new(buffer):track_selection(selection, { affinity = "inside" })
  for _, span in ipairs(bounds) do
    local from_row, from_col, to_row, to_col = unpack(span)
    if all_commented then
      edit:replace_bytes(to_row, to_col, to_row, to_col + #suffix, "")
      edit:replace_bytes(from_row, from_col - #prefix, from_row, from_col, "")
    else
      edit:replace_bytes(from_row, from_col, from_row, from_col, prefix)
      edit:replace_bytes(to_row, to_col, to_row, to_col, suffix)
    end
  end

  return edit:apply().selection, true
end

function M.new(state, history)
  local function command(toggle)
    return function()
      local selection = state.current_selection()
      local undo = history.undo_scope(selection)
      local updated, changed = toggle(selection)
      if not updated then
        return
      end

      state.set_preview_selection(updated, { sync_history = false })
      state.exit_extend_mode()
      if changed then
        undo.commit_now()
      end
    end
  end

  return {
    toggle_lines = command(M.toggle_lines),
    toggle_blocks = command(M.toggle_blocks),
  }
end

return M
