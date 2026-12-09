local M = {}
local clear_namespace = vim.api.nvim_create_namespace("axelcool1234-helix-selected-register")

function M.new(opts)
  local state = opts.state

  local registers = {
    default_yank_register = '"',
  }

  local stored = {}
  local selected = nil
  local selection_id = 0
  local last_search_register = "/"
  local last_native_command = vim.fn.getreg(":")
  local visible_static_registers = { "_", "#", ".", "%", "+", "*" }
  local static_descriptions = {
    ["+"] = "<system clipboard>",
    ["*"] = "<primary clipboard>",
    ["_"] = "<empty>",
    ["#"] = "<selection indices>",
    ["."] = "<selection contents>",
    ["%"] = "<document path>",
  }

  local function selection_index_values(selection)
    local values = {}
    for index = 1, selection:len() do
      values[index] = tostring(index)
    end
    return values
  end

  local function current_selection_texts()
    return state.current_selection():texts()
  end

  local function clipboard_contents(name)
    return vim.fn.getreg(name)
  end

  local function joined_contents(values)
    return table.concat(values, "\n")
  end

  local function normalize_name(name)
    return name or registers.default_yank_register
  end

  local function is_read_only(name)
    return name == "#" or name == "." or name == "%"
  end

  local function is_static_register(name)
    return static_descriptions[name] ~= nil
  end

  local function is_default_register(name)
    return name == "/" or name == ":" or name == '"' or name == "@"
  end

  local function is_printable_register(name)
    if type(name) ~= "string" or #name ~= 1 then
      return false
    end

    local byte = string.byte(name)
    return byte ~= nil and byte >= 33 and byte <= 126
  end

  local function is_user_register(name)
    return is_printable_register(name) and not is_static_register(name) and not is_default_register(name)
  end

  local function register_desc(values)
    if not values or #values == 0 then
      return nil
    end

    local text = values[1]:gsub("%s+", " ")
    if #values > 1 then
      text = text .. string.format(" | +%d more", #values - 1)
    end

    if #text > 48 then
      text = text:sub(1, 45) .. "..."
    end

    return text
  end

  local function preview_read(name)
    if name == "+" or name == "*" then
      return vim.deepcopy(stored[name] or {})
    end

    return registers.read(name)
  end

  local function sync_command_register()
    local command = vim.fn.getreg(":")
    if command ~= "" and command ~= last_native_command then
      stored[":"] = { command }
      last_native_command = command
    elseif command == "" then
      last_native_command = nil
    end
  end

  local function update_indicator(name)
    vim.g.helix_selected_register = name
    opts.refresh_statusline()
  end

  function registers.clear_selected()
    selected = nil
    selection_id = selection_id + 1
    vim.on_key(nil, clear_namespace)
    update_indicator(nil)
  end

  function registers.select(name)
    name = name or opts.getcharstr()
    if not name or name == "" then
      registers.clear_selected()
      return
    end

    selection_id = selection_id + 1
    local id = selection_id
    selected = name
    update_indicator(name)
    vim.on_key(function()
      vim.on_key(nil, clear_namespace)
      vim.schedule(function()
        -- The next mapped command can select another register before this runs.
        if selection_id == id then
          registers.clear_selected()
        end
      end)
    end, clear_namespace)
  end

  function registers.take_selected()
    local name = selected
    selected = nil
    return name
  end

  function registers.last_search_register()
    return last_search_register
  end

  function registers.set_last_search_register(name)
    if name and name ~= "" then
      last_search_register = name
    end
  end

  function registers.selectable_names()
    local names = {}
    for byte = 33, 126 do
      names[#names + 1] = string.char(byte)
    end
    return names
  end

  function registers.which_key_entries()
    local entries = {}

    for _, name in ipairs({ "/", ":", '"', "@" }) do
      local default_values = preview_read(name)
      if #default_values > 0 then
        entries[#entries + 1] = {
          name,
          function()
            registers.select(name)
          end,
          desc = register_desc(default_values),
        }
      end
    end

    local user_names = {}
    for name, values in pairs(stored) do
      if is_user_register(name) and values and #values > 0 then
        user_names[#user_names + 1] = name
      end
    end
    table.sort(user_names)

    for _, name in ipairs(user_names) do
      entries[#entries + 1] = {
        name,
        function()
          registers.select(name)
        end,
        desc = register_desc(registers.read(name)),
      }
    end

    for _, name in ipairs(visible_static_registers) do
      entries[#entries + 1] = {
        name,
        function()
          registers.select(name)
        end,
        desc = static_descriptions[name],
      }
    end

    return entries
  end

  function registers.which_key_items()
    local items = {}
    for index, entry in ipairs(registers.which_key_entries()) do
      items[index] = {
        key = entry[1],
        value = entry.desc or "",
        desc = "",
        order = index,
        action = entry[2],
      }
    end
    return items
  end

  function registers.read(name)
    name = normalize_name(name)

    if name == "_" then
      return {}
    end

    if name == "#" then
      return selection_index_values(state.current_selection())
    end

    if name == "." then
      return current_selection_texts()
    end

    if name == ":" then
      sync_command_register()
      return vim.deepcopy(stored[name] or {})
    end

    if name == "%" then
      local path = vim.api.nvim_buf_get_name(0)
      return { path ~= "" and path or "[No Name]" }
    end

    if name == "+" or name == "*" then
      local contents = clipboard_contents(name)
      local values = stored[name]
      if values and (joined_contents(values) == contents or contents == "") then
        return vim.deepcopy(values)
      end

      return contents == "" and {} or { contents }
    end

    return vim.deepcopy(stored[name] or {})
  end

  function registers.write(name, values)
    name = normalize_name(name)
    values = vim.deepcopy(values or {})

    if name == "_" then
      return true
    end

    if is_read_only(name) then
      return nil, string.format("Register [%s] is not writable", name)
    end

    if name == ":" then
      last_native_command = vim.fn.getreg(":")
    end

    stored[name] = values

    if name == "+" or name == "*" then
      vim.fn.setreg(name, joined_contents(values), "v")
    end

    return true
  end

  return registers
end

return M
