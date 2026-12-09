-- Give the child a real input loop so it runs Neovim's insert cascade and
-- processes queued Normal-mode keys without a Lua test chunk on the stack.
local channel = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless", "-n", "-u", "NONE", "-i", "NONE" }, { rpc = true })
assert(channel > 0, "could not start embedded Neovim")

local function lua(code, ...)
  return vim.rpcrequest(channel, "nvim_exec_lua", code, { ... })
end

local function input(keys, predicate, ...)
  local args = { ... }
  vim.rpcrequest(channel, "nvim_input", keys)
  assert(vim.wait(2000, function()
    return lua(predicate, unpack(args))
  end), "timed out after " .. keys)
end

local ok, err = xpcall(function()
  lua([[
    vim.o.runtimepath, vim.o.packpath = ...
    require("axelcool1234")
    local helix = require("axelcool1234.helix")
    local ns = vim.api.nvim_create_namespace("nvim.multicursor")
    function reset(lines)
      vim.cmd.enew({ bang = true })
      vim.bo.undolevels = -1
      vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
      vim.bo.undolevels = 1000
      vim.bo.endofline = false
    end
    function lines()
      return vim.api.nvim_buf_get_lines(0, 0, -1, false)
    end
    function cursors()
      return #vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {})
    end
    function selection()
      return helix.current_selection()
    end
  ]], vim.o.runtimepath, vim.o.packpath)

  lua([[reset({ "cat dog cat", "cat" })]])
  input("%scat<CR>i", [[return vim.fn.mode() == "i" and cursors() == 2]])
  input("X", [[return vim.deep_equal(lines(), { "Xcat dog Xcat", "Xcat" })]])
  input("<BS>∀<Esc>u", [[
    local s = selection()
    return cursors() == 0 and s:len() == 3 and s:primary():direction() == -1
      and vim.deep_equal(lines(), { "cat dog cat", "cat" })
  ]])
  input("U", [[
    return vim.deep_equal(lines(), { "∀cat dog ∀cat", "∀cat" })
      and vim.deep_equal(selection():texts(), { "cat", "cat", "cat" })
  ]])

  lua([[reset({ "é AX1 AX22", "👩‍💻 AX333" })]])
  input("%sAX[0-9]+<CR><M-;>)", [[return selection().primary_index == 2 and selection():len() == 3]])
  input("i界x<BS>é<Esc>", [[
    return cursors() == 0 and selection().primary_index == 2
      and vim.deep_equal(lines(), { "é 界éAX1 界éAX22", "👩‍💻 界éAX333" })
  ]])

  lua([[reset({ "cat dog cat", "cat" })]])
  input("%scat<CR>c", [[return vim.fn.mode() == "i" and cursors() == 2]])
  input("X<C-c>", [[
    return vim.fn.mode() == "n" and cursors() == 0
      and vim.deep_equal(lines(), { "X dog X", "X" })
  ]])
  input("u", [[
    return vim.deep_equal(lines(), { "cat dog cat", "cat" })
      and vim.deep_equal(selection():texts(), { "cat", "cat", "cat" })
  ]])

  lua([[reset({ "one two" })]])
  input("%sone|two<CR>oX<Esc>", [[
    local s = selection()
    return cursors() == 0 and s:len() == 2 and s.primary_index == 1
      and s:primary():cursor()[1] == 2 and vim.deep_equal(lines(), { "one two", "X", "X" })
  ]])
  input("u", [[return vim.deep_equal(lines(), { "one two" }) and selection():len() == 2]])

  lua([[reset({ "  one", "    two" }); vim.bo.autoindent = true]])
  input("COX<Esc>", [[
    return vim.deep_equal(lines(), { "  X", "  one", "    X", "    two" })
      and cursors() == 0 and selection():primary():cursor()[1] == 3
  ]])

  lua([[
    require("axelcool1234.options")
    reset({ "\tone", "  \ttwo" })
    vim.bo.autoindent = true
  ]])
  input("CoX<CR>Y<Esc>", [[
    return cursors() == 0 and vim.deep_equal(lines(), { "\tone", "\tX", "\tY", "  \ttwo", "  \tX", "  \tY" })
  ]])
  input("u", [[return cursors() == 0 and vim.deep_equal(lines(), { "\tone", "  \ttwo" })]])

  lua([[reset({ "cat", "cat" }); vim.bo.endofline = true]])
  input("jCOX<Esc>", [[
    return vim.deep_equal(lines(), { "cat", "X", "cat", "X", "" })
      and not vim.bo.endofline and selection():primary():cursor()[1] == 4
  ]])
  input("u", [[return vim.deep_equal(lines(), { "cat", "cat" }) and vim.bo.endofline]])

  lua([[reset({ "one", "two", "three" })]])
  input("QCiX<Esc>Quq", [[
    return cursors() == 0 and selection().primary_index == 3
      and vim.deep_equal(lines(), { "Xone", "Xtwo", "Xthree" })
  ]])

  lua([[
    reset({ "alpha token", "beta token", "gamma token", "omega keep" })
    local buffer = require("cmp_buffer.buffer")
    local opts = { keyword_length = 3, keyword_pattern = [=[\<\w\+]=], max_indexed_line_length = 1000 }
    local index = buffer.new(vim.api.nvim_get_current_buf(), opts)
    index:watch()
    index:index_range(0, #lines())
    local indexed = 0
    function index:index_line(row, text)
      indexed = indexed + 1
      return buffer.index_line(self, row, text)
    end
    function reset_index_count()
      index:get_words()
      indexed = 0
    end
    function check_index()
      index:get_words()
      local expected = buffer.new(vim.api.nvim_get_current_buf(), opts)
      expected:index_range(0, #lines())
      local equal = vim.deep_equal(index.lines_words, expected.lines_words)
      expected:close()
      return equal, indexed
    end
    require("todo-comments").setup({ highlight = { comments_only = false, throttle = 10 } })
    require("todo-comments.highlight").attach()
    function todo_sign_count()
      return #vim.fn.sign_getplaced(vim.api.nvim_get_current_buf(), { group = "todo-signs" })[1].signs
    end
  ]])
  local with_todos = { "alpha TODO: token", "beta TODO: token", "gamma TODO: token", "omega keep" }
  input("%stoken<CR>i", [[return vim.fn.mode() == "i" and cursors() == 2]])
  local prefix = ""
  for key in ("TODO: "):gmatch(".") do
    prefix = prefix .. key
    input(key, [[return lines()[3] == ...]], "gamma " .. prefix .. "token")
  end
  lua([[reset_index_count()]])
  input("<Esc>", [[return vim.fn.mode() == "n" and cursors() == 0 and todo_sign_count() == 3]])
  assert(lua([[return vim.deep_equal(lines(), ...)]], with_todos))
  local indexed = lua([[local same, count = check_index(); assert(same); return count]])
  assert(indexed == 2, "completion should index each replayed line once: " .. indexed)
  input("iZZ<CR>extra <Esc>", [[
    return vim.fn.mode() == "n" and cursors() == 0 and #lines() == 7 and check_index()
  ]])
  input("uu", [[
    return vim.deep_equal(lines(), { "alpha token", "beta token", "gamma token", "omega keep" })
      and check_index() and todo_sign_count() == 0
  ]])

  lua([[
    reset({ "a:x b:x c:x d:x" })
    vim.api.nvim_create_autocmd("CmdAtom", {
      callback = function(ev)
        if ev.data.lhs == "fx" then
          find_atom = ev.data
        end
      end,
    })
  ]])
  input("2fx", [[return find_atom and find_atom.count == 2 and find_atom.keys ~= nil]])
  lua([[vim.api.nvim_feedkeys(find_atom.keys, "n", false)]])
  assert(vim.wait(2000, function()
    return lua([[return selection():primary():cursor()[2] == 15]])
  end), "the resolved atom should replay the counted find")
end, debug.traceback)

vim.fn.jobstop(channel)
assert(ok, err)
print("native-multicursor-tests-ok")
