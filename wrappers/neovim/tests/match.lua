require("axelcool1234")
vim.cmd.runtime("plugin/filetypes.lua")
local helix = require("axelcool1234.helix")

local function feed(keys)
  local termcodes = vim.api.nvim_replace_termcodes(keys, true, false, true)
  vim.api.nvim_feedkeys(termcodes, "xt", false)
  vim.wait(150)
end

local function run_keys(sequence)
  if type(sequence) == "string" then
    feed(sequence)
    return
  end

  for _, keys in ipairs(sequence) do
    feed(keys)
  end
end

local function selection_texts()
  local ns = vim.api.nvim_get_namespaces()["axelcool1234-helix-selection"]
  if not ns then
    return {}
  end

  local texts = {}
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })) do
    local pieces = vim.api.nvim_buf_get_text(0, mark[2], mark[3], mark[4].end_row, mark[4].end_col, {})
    texts[#texts + 1] = table.concat(pieces, "\n")
  end

  return texts
end

local function secondary_cursor_count()
  local ns = vim.api.nvim_get_namespaces()["axelcool1234-helix-cursor"]
  if not ns then
    return 0
  end

  return #vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {})
end

local function reset_case(lines, filetype, row, col0)
  feed("<Esc>")
  vim.wait(20)
  vim.cmd("enew!")
  vim.bo.filetype = filetype or "text"
  vim.bo.endofline = false
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  if filetype and filetype ~= "text" then
    pcall(vim.treesitter.start, 0)
  end
  vim.api.nvim_win_set_cursor(0, { row, col0 })
end

local function assert_equal(actual, expected, label)
  if not vim.deep_equal(actual, expected) then
    error(label .. "\nexpected: " .. vim.inspect(expected) .. "\nactual:   " .. vim.inspect(actual))
  end
end

local function current_lines()
  return vim.api.nvim_buf_get_lines(0, 0, -1, false)
end

local cases = {
  {
    name = "mim between quoted segments no-op",
    run = function()
      reset_case({ "- Figure out `direnv` + `lorri` and add support" }, "text", 1, 22)
      run_keys("mim")
      assert_equal(selection_texts(), {}, "mim should not select between quote pairs")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 22 }, "cursor should stay put")
    end,
  },
  {
    name = "explicit same-char selects across separator",
    run = function()
      reset_case({ "- Figure out `direnv` + `lorri` and add support" }, "text", 1, 22)
      run_keys("mi`")
      assert_equal(selection_texts(), { " + " }, "mi` should select text between surrounding backticks")
    end,
  },
  {
    name = "mam climbs from quotes to brackets",
    run = function()
      reset_case({ '  { "File picker", "<leader>f", find_files, "n" },' }, "lua", 1, 7)
      run_keys("mam")
      assert_equal(selection_texts(), { '"File picker"' }, "first mam should select quotes")
      run_keys("mam")
      assert_equal(selection_texts(), { '{ "File picker", "<leader>f", find_files, "n" }' }, "second mam should select braces")
    end,
  },
  {
    name = "mam prefers containing structural pair over stray quote span",
    run = function()
      reset_case({
        [[local hidden_keys = { "g'" }]],
        [[local keys = {]],
        [[  { "Goto column", "g|", helix.goto_column, mode = "n" },]],
        [[  { "Goto definition", "gd", '<cmd>lua require("telescope.builtin").lsp_definitions({ reuse_win = true })<CR>', mode = "n" },]],
        [[}]],
      }, "lua", 3, 7)
      run_keys("mam")
      assert_equal(selection_texts(), { '"Goto column"' }, "first mam should select the string")
      run_keys("mam")
      assert_equal(selection_texts(), { '{ "Goto column", "g|", helix.goto_column, mode = "n" }' }, "second mam should select the entry braces")
      run_keys("mam")
      assert_equal(selection_texts(), {
        [[{
  { "Goto column", "g|", helix.goto_column, mode = "n" },
  { "Goto definition", "gd", '<cmd>lua require("telescope.builtin").lsp_definitions({ reuse_win = true })<CR>', mode = "n" },
}]],
      }, "third mam should select the containing keys table, not a stray quote span")
    end,
  },
  {
    name = "plain mam stops when no enclosing pair remains",
    run = function()
      reset_case({
        "before <",
        '{ "Word", "maw", mode = "n" },',
        '{ "Shift right", ">", helix.shift_right, mode = "n" },',
        "> after",
      }, "text", 2, 4)
      run_keys("mam")
      assert_equal(selection_texts(), { '{ "Word", "maw", mode = "n" }' }, "first mam should select the local braces")
      run_keys("mam")
      assert_equal(selection_texts(), { '<\n{ "Word", "maw", mode = "n" },\n{ "Shift right", ">' }, "second mam should select the nearest enclosing plain-text angle brackets")
      run_keys("mam")
      assert_equal(selection_texts(), { '<\n{ "Word", "maw", mode = "n" },\n{ "Shift right", ">' }, "third mam should stay put when no larger enclosing pair exists")
      run_keys("ma{")
      assert_equal(selection_texts(), { '{ "Shift right", ">", helix.shift_right, mode = "n" }' }, "explicit ma{ should select the brace pair around the current cursor")
    end,
  },
  {
    name = "explicit same-char uses cursor after plain mam",
    run = function()
      reset_case({
        "before <",
        '{ "Word", "maw", mode = "n" },',
        '{ "Shift right", ">", helix.shift_right, mode = "n" },',
        "> after",
      }, "text", 2, 4)
      run_keys("mam")
      run_keys("mam")
      assert_equal(selection_texts(), { '<\n{ "Word", "maw", mode = "n" },\n{ "Shift right", ">' }, "second mam should select the nearest enclosing plain-text angle brackets")
      run_keys('ma"')
      assert_equal(selection_texts(), { '">"' }, 'explicit ma" should use the current cursor instead of the full selection bounds')
    end,
  },
  {
    name = "plain mam prefers bracket under cursor",
    run = function()
      reset_case({
        '{ "Goto next diagnostic", "]d", function() vim.diagnostic.jump({ count = 1, float = true }) end, mode = "n" },',
      }, "text", 1, 40)
      run_keys("mam")
      assert_equal(selection_texts(), { "()" }, "implicit mam on an opening paren should select that paren pair before climbing to enclosing braces")
    end,
  },
  {
    name = "plain mam keeps touched close bracket pair",
    run = function()
      reset_case({
        '{ "Left bracket", "[", mode = "n" },',
        '{ "Right bracket", "]", mode = "n", group = true },',
      }, "text", 2, 19)
      run_keys("v")
      run_keys("h")
      run_keys("mam")
      assert_equal(selection_texts(), { '[", mode = "n" },\n{ "Right bracket", "]' }, "implicit mam should keep the nearest bracket pair when the current selection touches the close bracket")
    end,
  },
  {
    name = "mi explicit paren selects inner text",
    run = function()
      reset_case({ "some (text) here" }, "text", 1, 7)
      run_keys("mi(")
      assert_equal(selection_texts(), { "text" }, "mi( should select inside parens")
    end,
  },
  {
    name = "plain mam repeat follows nearest forward enclosing pair",
    run = function()
      reset_case({
        '{ "Earlier", "[<C-Q>", mode = "n" },',
        '{ "Goto next diagnostic", "]d", mode = "n" },',
      }, "text", 2, 27)
      run_keys("v")
      run_keys("h")
      run_keys("mam")
      assert_equal(selection_texts(), { '[<C-Q>", mode = "n" },\n{ "Goto next diagnostic", "]' }, "first mam should follow the nearest forward enclosing pair instead of preferring a smaller local pair")
      run_keys("mam")
      assert_equal(selection_texts(), { '[<C-Q>", mode = "n" },\n{ "Goto next diagnostic", "]' }, "second mam should stay put when no larger enclosing pair exists")
    end,
  },
  {
    name = "ma explicit paren selects pair",
    run = function()
      reset_case({ "some (text) here" }, "text", 1, 7)
      run_keys("ma(")
      assert_equal(selection_texts(), { "(text)" }, "ma( should select around parens")
    end,
  },
  {
    name = "ma explicit plain pair climbs from exact selection",
    run = function()
      reset_case({ "x { a { b } c } y" }, "text", 1, 8)
      run_keys("ma{")
      assert_equal(selection_texts(), { "{ b }" }, "first ma{ should select the inner brace pair")
      run_keys("ma{")
      assert_equal(selection_texts(), { "{ a { b } c }" }, "second ma{ should climb to the next enclosing brace pair when the current selection already matches braces exactly")
    end,
  },
  {
    name = "mam no-op when no outer pair",
    run = function()
      reset_case({ "- Figure out `direnv` + `lorri` and add support" }, "text", 1, 15)
      run_keys("mam")
      assert_equal(selection_texts(), {}, "implicit mam should ignore plain backticks")
      run_keys("mam")
      assert_equal(selection_texts(), {}, "repeated implicit mam should remain a no-op")
    end,
  },
  {
    name = "mam plain same-char quotes are ignored without treesitter",
    run = function()
      reset_case({ [[plain "double" and 'single' quotes]] }, "text", 1, 8)
      run_keys("mam")
      assert_equal(selection_texts(), {}, "implicit mam should ignore double quotes in plain text")

      reset_case({ [[plain "double" and 'single' quotes]] }, "text", 1, 22)
      run_keys("mam")
      assert_equal(selection_texts(), {}, "implicit mam should ignore single quotes in plain text")
    end,
  },
  {
    name = "mim nested counts",
    run = function()
      local line = "(so (many (good) text) here)"
      reset_case({ line }, "text", 1, 12)
      run_keys("1mim")
      assert_equal(selection_texts(), { "good" }, "1mim should select innermost contents")
      reset_case({ line }, "text", 1, 12)
      run_keys("2mim")
      assert_equal(selection_texts(), { "many (good) text" }, "2mim should select next outer contents")
      reset_case({ line }, "text", 1, 12)
      run_keys("3mim")
      assert_equal(selection_texts(), { "so (many (good) text) here" }, "3mim should select outermost contents")
    end,
  },
  {
    name = "mam nested counts",
    run = function()
      local line = "(so (many (good) text) here)"
      reset_case({ line }, "text", 1, 12)
      run_keys("1mam")
      assert_equal(selection_texts(), { "(good)" }, "1mam should select innermost pair")
      reset_case({ line }, "text", 1, 12)
      run_keys("2mam")
      assert_equal(selection_texts(), { "(many (good) text)" }, "2mam should select next outer pair")
      reset_case({ line }, "text", 1, 12)
      run_keys("3mam")
      assert_equal(selection_texts(), { "(so (many (good) text) here)" }, "3mam should select outermost pair")
    end,
  },
  {
    name = "mim mixed braces counts",
    run = function()
      local line = "(so [many {good} text] here)"
      reset_case({ line }, "text", 1, 12)
      run_keys("1mim")
      assert_equal(selection_texts(), { "good" }, "1mim should select inner mixed contents")
      reset_case({ line }, "text", 1, 12)
      run_keys("2mim")
      assert_equal(selection_texts(), { "many {good} text" }, "2mim should select bracket contents")
      reset_case({ line }, "text", 1, 12)
      run_keys("3mim")
      assert_equal(selection_texts(), { "so [many {good} text] here" }, "3mim should select paren contents")
    end,
  },
  {
    name = "mdm ignores plain same-char pairs",
    run = function()
      reset_case({ "- Figure out `direnv` + `lorri` and add the needed support" }, "text", 1, 17)
      run_keys("mdm")
      assert_equal(current_lines(), { "- Figure out `direnv` + `lorri` and add the needed support" }, "mdm should not delete plain backtick pairs")
    end,
  },
  {
    name = "md explicit deletes explicit pair",
    run = function()
      reset_case({ "some (text) here" }, "text", 1, 7)
      run_keys("md(")
      assert_equal(current_lines(), { "some text here" }, "md( should delete explicit pair")
    end,
  },
  {
    name = "mdm keeps multicursor state after deleting nearest pairs",
    run = function()
      reset_case({ "(a)", "(b)" }, "text", 1, 1)
      helix.copy_selection_on_adjacent_line(1)
      run_keys("mdm")
      assert_equal(current_lines(), { "a", "b" }, "mdm should delete the nearest surround pair at every cursor")
      assert_equal(secondary_cursor_count(), 1, "mdm should preserve the multicursor preview after deleting pairs")
    end,
  },
  {
    name = "mdm in markdown code span prefers backticks over inner angle brackets",
    run = function()
      reset_case({ "- `<C-Space>` should work when typing a command." }, "markdown", 1, 7)
      run_keys("mdm")
      assert_equal(current_lines(), { "- <C-Space> should work when typing a command." }, "mdm inside markdown inline code should delete the surrounding backticks, not the inner angle brackets")
    end,
  },
  {
    name = "mdm in markdown code span finds backticks around miT",
    run = function()
      reset_case({ "- Implement `miT`/`maT` and `[T`/`]T`." }, "markdown", 1, 14)
      run_keys("mdm")
      assert_equal(current_lines(), { "- Implement miT/`maT` and `[T`/`]T`." }, "mdm inside `miT` should delete the surrounding markdown backticks")
    end,
  },
  {
    name = "mdm in markdown code span works from interior cursor positions",
    run = function()
      reset_case({ "- Implement `miT`/`maT` and `[T`/`]T`." }, "markdown", 1, 14)
      run_keys("mdm")
      assert_equal(current_lines(), { "- Implement miT/`maT` and `[T`/`]T`." }, "mdm with the cursor on the interior `i` should still resolve the surrounding backticks")

      reset_case({ "- Implement `miT`/`maT` and `[T`/`]T`." }, "markdown", 1, 30)
      run_keys("mdm")
      assert_equal(current_lines(), { "- Implement `miT`/`maT` and [T/`]T`." }, "mdm with the cursor on the interior `[T` code span should still resolve the surrounding backticks")
    end,
  },
  {
    name = "2mdm ignores plain same-char pairs when counting",
    run = function()
      reset_case({ "- Figure out [`direnv`] + `lorri` and add the needed support" }, "text", 1, 18)
      run_keys("2mdm")
      assert_equal(current_lines(), { "- Figure out [`direnv`] + `lorri` and add the needed support" }, "2mdm should not count plain same-char pairs")
    end,
  },
  {
    name = "md explicit ambiguous no-op",
    run = function()
      reset_case({ "some `text` here" }, "text", 1, 5)
      run_keys("md`")
      assert_equal(current_lines(), { "some `text` here" }, "md` should not edit on ambiguous cursor")
    end,
  },
  {
    name = "mr nearest replaces nearest pair",
    run = function()
      reset_case({ "some (text) here" }, "text", 1, 7)
      run_keys("mrm[")
      assert_equal(current_lines(), { "some [text] here" }, "mrm should replace nearest pair")
    end,
  },
  {
    name = "mr explicit replaces explicit pair",
    run = function()
      reset_case({ "some (text) here" }, "text", 1, 7)
      run_keys("mr([")
      assert_equal(current_lines(), { "some [text] here" }, "mr( [ should replace explicit pair")
    end,
  },
  {
    name = "mrm counted outer replacement",
    run = function()
      reset_case({ 'fn main() { let _ = (("123", "123")); } ' }, "rust", 1, 24)
      run_keys("2mrm{")
      assert_equal(current_lines(), { 'fn main() { let _ = ({"123", "123"}); } ' }, "2mrm{ should replace next outer pair")
    end,
  },
  {
    name = "mi explicit ambiguous no-op",
    run = function()
      reset_case({ "some `text` here" }, "text", 1, 5)
      run_keys("mi`")
      assert_equal(selection_texts(), {}, "mi` should not select when cursor is on ambiguous delimiter")
    end,
  },
  {
    name = "explicit quotes use the parsed delimiters",
    run = function()
      local c = [[const char *label = "café ] (";]]
      local opening = c:find('"', 1, true)
      reset_case({ c }, "c", 1, opening - 1)
      run_keys('ma"')
      assert_equal(selection_texts(), { '"café ] ("' }, "ma should select the C string from its opening quote")
      reset_case({ c }, "c", 1, c:find('"', opening + 1, true) - 1)
      run_keys('mi"')
      assert_equal(selection_texts(), { "café ] (" }, "mi should select the payload from the closing quote")

      local lean = [[def close : Char := ']']]
      reset_case({ lean }, "lean", 1, lean:find("'", 1, true) - 1)
      run_keys("ma'")
      assert_equal(selection_texts(), { "']'" }, "ma should select the Lean character literal from its opening quote")
      run_keys("md'")
      assert_equal(current_lines(), { "def close : Char := ]" }, "md should remove both parsed quotes")

      reset_case({ 'const char *empty = "";' }, "c", 1, 20)
      run_keys('mi"')
      assert_equal(selection_texts(), {}, "mi should leave an empty literal unselected")

      local lua = [[return f("first", "second", "third")]]
      reset_case({ lua }, "lua", 1, lua:find("second", 1, true) - 1)
      run_keys('2ma"')
      assert_equal(selection_texts(), {}, "count two should stay put when there is only one enclosing string")
    end,
  },
  {
    name = "Lua long string brackets count and edit as whole tokens",
    run = function()
      local line = "local long = [=[ another ) } [ ]=]"
      local cursor = line:find("[ ]", 1, true) - 1
      reset_case({ line }, "lua", 1, cursor)
      run_keys("2mdm")
      assert_equal(current_lines(), { line }, "the decoy bracket inside the string should not count")
      run_keys("mim")
      assert_equal(selection_texts(), { " another ) } [ " }, "mim should exclude all characters of the delimiters")

      reset_case({ line }, "lua", 1, cursor)
      run_keys('mrm"')
      assert_equal(current_lines(), { 'local long = " another ) } [ "' }, "mrm should replace the complete delimiter tokens")

      local call = "return f([==[payload]==])"
      reset_case({ call }, "lua", 1, call:find("payload", 1, true) - 1)
      run_keys("2mdm")
      assert_equal(current_lines(), { "return f[==[payload]==]" }, "count two should reach a real enclosing pair")
    end,
  },
  {
    name = "subscript delimiter matching stays inside the relevant scope",
    run = function()
      local lua = "return (values[2])[1]"
      reset_case({ lua }, "lua", 1, lua:find("values", 1, true) - 1)
      run_keys("mm")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, lua:find(")", 1, true) - 1 },
        "mm should reach the enclosing parenthesis from the receiver")

      reset_case({ lua }, "lua", 1, lua:find("2", 1, true) - 1)
      run_keys("mm")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, lua:find("]", 1, true) - 1 },
        "mm should reach the index bracket from inside the index")

      local ts = "function pick() { return (values[1][0] + 2); }"
      reset_case({ ts }, "typescript", 1, ts:find("0", 1, true) - 1)
      run_keys("mrm'")
      assert_equal(current_lines(), { "function pick() { return (values[1]'0' + 2); }" },
        "mrm should replace the index brackets")
    end,
  },
  {
    name = "parsed composite delimiters behave the same from either endpoint",
    run = function()
      local cases = {
        { "nix", [[let label = "value"; in '']], "${", "label", "}", "''" },
        { "nix", "let notes = ", "''", "hello [ }", "''", "; in notes" },
        { "python", "notes = ", '"""', "hello [ }", '"""', "" },
        { "rust", "let raw = ", 'r##"', ' [ } "# café ', '"##', ";" },
      }
      for _, case in ipairs(cases) do
        local filetype, prefix, opening, content, closing, suffix = unpack(case)
        local line = prefix .. opening .. content .. closing .. suffix
        local first = #prefix
        local last = first + #opening + #content
        for _, cursor in ipairs({ first, last }) do
          reset_case({ line }, filetype, 1, cursor)
          run_keys("mm")
          assert_equal(vim.api.nvim_win_get_cursor(0), { 1, cursor == first and last or first },
            filetype .. " mm should land at the start of the opposite delimiter")
          run_keys("mim")
          assert_equal(selection_texts(), { content }, filetype .. " mim should select only the complete payload")

          reset_case({ line }, filetype, 1, cursor)
          run_keys("mdm")
          assert_equal(current_lines(), { prefix .. content .. suffix },
            filetype .. " mdm should remove both complete delimiters")

          reset_case({ line }, filetype, 1, cursor)
          run_keys("mrm[")
          assert_equal(current_lines(), { prefix .. "[" .. content .. "]" .. suffix },
            filetype .. " mrm should replace both complete delimiters")
        end
      end
    end,
  },
  {
    name = "Typst math dollars and comment navigation use syntax",
    run = function()
      local line = "Inline math $ (a + b) / c $."
      local opening = line:find("$", 1, true)
      local closing = line:find("$", opening + 1, true)
      reset_case({ line }, "typst", 1, opening - 1)
      run_keys("mm")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, closing - 1 }, "mm should reach the closing math delimiter")
      run_keys("ma$")
      assert_equal(selection_texts(), { "$ (a + b) / c $" }, "ma should select the whole math region")

      reset_case({ '#let title = "hello"', "// A comment", "#title" }, "typst", 1, 14)
      run_keys("]c")
      assert_equal(selection_texts(), { "// A comment" }, "]c should select the next Typst comment")
      reset_case({ '#let title = "hello"', "// A comment", "#title" }, "typst", 3, 2)
      run_keys("[c")
      assert_equal(selection_texts(), { "// A comment" }, "[c should select the previous Typst comment")
    end,
  },
  {
    name = "Typst textobjects select arguments and function bodies",
    run = function()
      local diagram = '#diagram($ a hom("x", ->) $)'
      reset_case({ diagram }, "typst", 1, diagram:find("hom", 1, true) - 1)
      run_keys("mia")
      assert_equal(selection_texts(), { '$ a hom("x", ->) $' }, "mia should find the containing math argument")

      reset_case({ "#f(alpha, beta)" }, "typst", 1, 4)
      run_keys("maa")
      assert_equal(selection_texts(), { "alpha," }, "maa should include the argument's following comma")

      local declaration = "#let f(x) = x + 1"
      reset_case({ declaration }, "typst", 1, #declaration - 1)
      run_keys("mif")
      assert_equal(selection_texts(), { "x + 1" }, "mif should select the function body")
    end,
  },
  {
    name = "CSS rules and typed TSX parameters use the wrapped Helix queries",
    run = function()
      local rule = '.label[data-kind="active"] { color: red; }'
      reset_case({ rule }, "css", 1, 21)
      run_keys("maf")
      assert_equal(selection_texts(), { rule }, "maf should select the CSS rule around its selector")
      run_keys("<A-I>")
      assert_equal(selection_texts(), { '.label[data-kind="active"]', "{ color: red; }" },
        "alt-I should separate the rule's selector and declaration block")

      reset_case({ "function Label({ value }: { value: number }) { return <p>{value}</p> }" }, "typescriptreact", 1, 31)
      run_keys("mia")
      assert_equal(selection_texts(), { "{ value }: { value: number }" }, "mia should select the complete typed argument")
    end,
  },
  {
    name = "mim no-op without surrounding pair",
    run = function()
      reset_case({ "some text here" }, "text", 1, 7)
      run_keys("mim")
      assert_equal(selection_texts(), {}, "mim should do nothing without a pair")
    end,
  },
  {
    name = "maw no-op on separating whitespace",
    run = function()
      reset_case({ "- Replace recorder script" }, "text", 1, 1)
      run_keys("maw")
      assert_equal(selection_texts(), {}, "maw should not select punctuation-adjacent whitespace")
    end,
  },
  {
    name = "maw prefers trailing whitespace on word",
    run = function()
      reset_case({ "- Replace recorder script" }, "text", 1, 2)
      run_keys("maw")
      assert_equal(selection_texts(), { "Replace " }, "maw should include trailing whitespace when available")
    end,
  },
  {
    name = "miw selects word only",
    run = function()
      reset_case({ "- Replace recorder script" }, "text", 1, 2)
      run_keys("miw")
      assert_equal(selection_texts(), { "Replace" }, "miw should select the word without surrounding whitespace")
    end,
  },
  {
    name = "word textobjects distinguish Unicode letters, symbols, and whitespace",
    run = function()
      reset_case({ "[x✝]" }, "text", 1, 2)
      run_keys("miw")
      assert_equal(selection_texts(), { "✝" }, "miw should separate the cross from the closing bracket")

      reset_case({ "[x✝]" }, "text", 1, 2)
      run_keys("miW")
      assert_equal(selection_texts(), { "[x✝]" }, "miW should group adjacent non-whitespace characters")

      reset_case({ "(日本語)" }, "text", 1, #"(日")
      run_keys("miw")
      assert_equal(selection_texts(), { "日本語" }, "miw should separate Unicode letters from punctuation")

      reset_case({ "日本語 次" }, "text", 1, #"日")
      run_keys("maw")
      assert_equal(selection_texts(), { "日本語 " }, "maw should include a trailing narrow no-break space")
    end,
  },
  {
    name = "word objects distinguish word separators from around padding",
    run = function()
      reset_case({ "x alpha\u{1680}beta" }, "text", 1, 2)
      run_keys("maw")
      assert_equal(selection_texts(), { " alpha" }, "maw should prefer leading padding when Ogham space follows the word")

      reset_case({ "alpha\u{200B}beta" }, "text", 1, 0)
      run_keys("miW")
      assert_equal(selection_texts(), { "alpha\u{200B}beta" }, "miW should include the format character within the WORD")

      reset_case({ "alpha \u{0301}  beta" }, "text", 1, 0)
      run_keys("maw")
      assert_equal(selection_texts(), { "alpha \u{0301}" }, "maw should include the whole boundary grapheme and stop at its combining mark")
    end,
  },
  {
    name = "word objects at EOF and on backward selections",
    run = function()
      reset_case({ "alpha beta" }, "text", 1, 0)
      run_keys({ "99l", "miw" })
      assert_equal(selection_texts(), { "beta" }, "miw should look back from the empty end of an unterminated line")

      reset_case({ "alpha beta" }, "text", 1, 0)
      run_keys({ "%", "sph|et<CR>", "<M-;>", "v", "miw" })
      assert_equal(selection_texts(), { "alpha", "beta" }, "miw should extend both selections to their words")
      for _, entry in ipairs(helix.current_selection().ranges) do
        assert_equal(entry:direction(), -1, "miw in Select mode should preserve a backward selection")
      end
    end,
  },
  {
    name = "map advances to next paragraph when repeated",
    run = function()
      reset_case({ "first", "", "second", "", "third", "" }, "text", 1, 0)
      run_keys("map")
      assert_equal(selection_texts(), { "first\n\n" }, "first map should select the current paragraph around")
      run_keys("map")
      assert_equal(selection_texts(), { "second\n\n" }, "second map should advance to the next paragraph")
    end,
  },
  {
    name = "mip stays on current paragraph when repeated",
    run = function()
      reset_case({ "first", "", "second", "", "third", "" }, "text", 1, 0)
      run_keys("mip")
      assert_equal(selection_texts(), { "first\n" }, "first mip should select the current paragraph inside")
      run_keys("mip")
      assert_equal(selection_texts(), { "first\n" }, "second mip should stay on the current paragraph interior")
    end,
  },
  {
    name = "map after mip selects around the same paragraph",
    run = function()
      reset_case({ "first", "", "second", "", "third", "" }, "text", 1, 0)
      run_keys("mip")
      assert_equal(selection_texts(), { "first\n" }, "mip should select the paragraph interior")
      run_keys("map")
      assert_equal(selection_texts(), { "first\n\n" }, "map after mip should select around the same paragraph")
    end,
  },
  {
    name = "paragraph textobjects honor counts",
    run = function()
      reset_case({ "last two", "", "paragraph", "", "without whitespaces", "", "after" }, "text", 3, 0)
      run_keys("2mip")
      assert_equal(selection_texts(), { "paragraph\n\nwithout whitespaces\n" }, "2mip should select two paragraphs without trailing blank lines")

      reset_case({ "last two", "", "paragraph", "", "without whitespaces", "", "after" }, "text", 3, 0)
      run_keys("2map")
      assert_equal(selection_texts(), { "paragraph\n\nwithout whitespaces\n\n" }, "2map should select two paragraphs including the trailing blank block")
    end,
  },
  {
    name = "paragraph textobjects share boundaries across rows and refresh after edits",
    run = function()
      local lines = { "TAG first" }
      for row = 2, 129 do
        lines[row] = row == 129 and "TAG last" or "continuation"
      end
      lines[130] = "\t\v"
      lines[131] = "tail"
      reset_case(lines, "text", 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("TAG")
      assert_equal(helix.current_selection():len(), 2, "heads should start on either side of the read boundary")
      run_keys("mip")
      local paragraph = table.concat(lines, "\n", 1, 129) .. "\n"
      assert_equal(selection_texts(), { paragraph }, "both heads should select the same paragraph")

      run_keys("<Esc>")
      vim.api.nvim_buf_set_lines(0, 129, 130, true, { "continued" })
      vim.api.nvim_win_set_cursor(0, { 1, 0 })
      run_keys("mip")
      assert_equal(selection_texts(), { paragraph .. "continued\ntail" }, "an edited separator should join the paragraphs")
    end,
  },
  {
    name = "map after trim reselects the same paragraph",
    run = function()
      reset_case({ "first", "", "second", "", "third", "" }, "text", 1, 0)
      run_keys("map")
      run_keys("_")
      assert_equal(selection_texts(), { "first" }, "trim should remove the paragraph boundary from map")
      run_keys("map")
      assert_equal(selection_texts(), { "first\n\n" }, "map after trim should reselect the same paragraph")
    end,
  },
  {
    name = "mip advances once selection reaches paragraph boundary",
    run = function()
      reset_case({ "first", "", "second", "", "third", "" }, "text", 1, 0)
      run_keys("mip")
      run_keys("v")
      run_keys("j")
      run_keys("v")
      assert_equal(selection_texts(), { "first\n\n" }, "select mode extension should reach the full paragraph boundary")
      run_keys("mip")
      assert_equal(selection_texts(), { "second\n" }, "mip should advance once the current selection reaches the paragraph end")
    end,
  },
  {
    name = "textobject extends existing selection in select mode",
    run = function()
      reset_case({ "one two three" }, "text", 1, 0)
      run_keys("v")
      run_keys("w")
      assert_equal(selection_texts(), { "one " }, "word motion in select mode should preserve the original anchor")
      run_keys("miw")
      assert_equal(selection_texts(), { "one two" }, "miw in select mode should extend the current selection instead of replacing it")
    end,
  },
  {
    name = "pair textobjects expand point selection in select mode",
    run = function()
      reset_case({ '{ "Select mode", "v", helix.toggle_select_mode, mode = "n" },' }, "text", 1, 19)
      run_keys("v")
      run_keys("mam")
      assert_equal(selection_texts(), { '{ "Select mode", "v", helix.toggle_select_mode, mode = "n" }' }, "mam in select mode should expand a point selection to the full matched pair")

      reset_case({ '{ "Select mode", "v", helix.toggle_select_mode, mode = "n" },' }, "text", 1, 19)
      run_keys("v")
      run_keys("ma{")
      assert_equal(selection_texts(), { '{ "Select mode", "v", helix.toggle_select_mode, mode = "n" }' }, "ma{ in select mode should expand a point selection to the explicit pair")

      reset_case({ '{ "Select mode", "v", helix.toggle_select_mode, mode = "n" },' }, "text", 1, 19)
      run_keys("v")
      run_keys("mi{")
      assert_equal(selection_texts(), { ' "Select mode", "v", helix.toggle_select_mode, mode = "n" ' }, "mi{ in select mode should expand a point selection to the inner explicit pair")
    end,
  },
  {
    name = "mim expands point selection in select mode",
    run = function()
      reset_case({ '{ "Select mode", "v", helix.toggle_select_mode, mode = "n" },' }, "text", 1, 19)
      run_keys("v")
      run_keys("mim")
      assert_equal(selection_texts(), { ' "Select mode", "v", helix.toggle_select_mode, mode = "n" ' }, "mim in select mode should expand a point selection to the inner nearest pair")
    end,
  },
  {
    name = "paragraph textobject extends existing selection in select mode",
    run = function()
      reset_case({ "first", "", "second", "" }, "text", 1, 0)
      run_keys("v")
      run_keys("]p")
      assert_equal(selection_texts(), { "first\n\n" }, "paragraph motion in select mode should preserve the original anchor")
      run_keys("mip")
      assert_equal(selection_texts(), { "first\n\nsecond\n" }, "mip in select mode should extend the selection through the matched paragraph")
    end,
  },
  {
    name = "ma explicit same-char stays put on ambiguous cursor",
    run = function()
      reset_case({
        '  { "Goto first change", "[G", function() helix.goto_change("first") end, mode = "n" },',
        '  { "Goto previous function", "[f", function() helix.goto_textobject("function", "backward") end, mode = "n" },',
      }, "lua", 2, 11)
      run_keys('ma"')
      assert_equal(selection_texts(), { '"Goto previous function"' }, 'first ma" should select the current string')
      run_keys('ma"')
      assert_equal(selection_texts(), { '"Goto previous function"' }, 'second ma" should stay put when the cursor is directly on the quote')
    end,
  },
  {
    name = "maf outer-repeats to containing treesitter object",
    run = function()
      reset_case({
        "local function outer()",
        "  local function inner()",
        "    return 1",
        "  end",
        "end",
      }, "lua", 3, 6)
      run_keys("maf")
      assert_equal(selection_texts(), { "local function inner()\n    return 1\n  end" }, "first maf should select the inner function")
      run_keys("maf")
      assert_equal(selection_texts(), { "local function outer()\n  local function inner()\n    return 1\n  end\nend" }, "second maf should outer-repeat to the containing function")
    end,
  },
  {
    name = "mif stays put until treesitter object reaches outer boundary",
    run = function()
      reset_case({
        "local function outer()",
        "  local function inner()",
        "    return 1",
        "  end",
        "end",
      }, "lua", 3, 6)
      run_keys("mif")
      assert_equal(selection_texts(), { "return 1" }, "first mif should select the function body")
      run_keys("mif")
      assert_equal(selection_texts(), { "return 1" }, "second mif should stay on the same inside selection")
    end,
  },
  {
    name = "maf and mif use function textobject",
    run = function()
      reset_case({ "local function f(a, b)", "  return a + b", "end" }, "lua", 2, 4)
      run_keys("maf")
      assert_equal(selection_texts(), { "local function f(a, b)\n  return a + b\nend" }, "maf should select around the function")
      reset_case({ "local function f(a, b)", "  return a + b", "end" }, "lua", 2, 4)
      run_keys("mif")
      assert_equal(selection_texts(), { "return a + b" }, "mif should select inside the function")
    end,
  },
  {
    name = "maa and mia use parameter textobject",
    run = function()
      reset_case({ "local function f(a, b)", "  return a + b", "end" }, "lua", 1, 17)
      run_keys("maa")
      assert_equal(selection_texts(), { "a," }, "maa should include the optional trailing comma from parameter.around")
      reset_case({ "local function f(a, b)", "  return a + b", "end" }, "lua", 1, 17)
      run_keys("mia")
      assert_equal(selection_texts(), { "a" }, "mia should select inside the parameter")
    end,
  },
  {
    name = "mac and mic use comment textobject",
    run = function()
      reset_case({ "-- hello world" }, "lua", 1, 3)
      run_keys("mac")
      assert_equal(selection_texts(), { "-- hello world" }, "mac should select around the comment")
      reset_case({ "-- hello world" }, "lua", 1, 3)
      run_keys("mic")
      assert_equal(selection_texts(), { "-- hello world" }, "mic should follow Helix's comment.inside capture")
    end,
  },
  {
    name = "comment navigation in select mode moves the cursor and retains the anchor",
    run = function()
      local lines = { "local item = 1", "-- nearest", "local item = 2", "-- other" }
      reset_case(lines, "lua", 1, 6)
      run_keys("v]c")
      assert_equal(selection_texts(), { "item = 1\n-- nearest" }, "]c should extend to the end of the comment")
      run_keys("]c")
      assert_equal(selection_texts(), { "item = 1\n-- nearest\nlocal item = 2\n-- other" },
        "repeated ]c should keep the original anchor")
      run_keys("[c")
      assert_equal(selection_texts(), { "item = 1\n-- nearest" },
        "[c should move back to the previous comment without moving the anchor")

      reset_case(lines, "lua", 3, 2)
      run_keys("v[c")
      assert_equal(selection_texts(), { "-- nearest\nloc" }, "[c should extend backward to the start of the comment")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 2, 0 }, "the backward motion should leave the cursor on the comment")
    end,
  },
  {
    name = "maT and miT use test textobject",
    run = function()
      reset_case({
        "#[test]",
        "fn first() {",
        "    assert!(true);",
        "}",
      }, "rust", 3, 4)
      run_keys("maT")
      assert_equal(selection_texts(), { "#[test]\nfn first() {\n    assert!(true);\n}" },
        "maT should include the test attribute so deleting the test removes its annotation")

      reset_case({
        "#[test]",
        "fn first() {",
        "    assert!(true);",
        "}",
      }, "rust", 3, 4)
      run_keys("miT")
      assert_equal(selection_texts(), { "{\n    assert!(true);\n}" }, "miT should select inside the Rust test body")
    end,
  },
  {
    name = "mae and mie use entry textobject",
    run = function()
      reset_case({ "local x = { a = 1, b = 2 }" }, "lua", 1, 16)
      run_keys("mae")
      assert_equal(selection_texts(), { "a = 1" }, "mae should select around the table entry")
      reset_case({ "local x = { a = 1, b = 2 }" }, "lua", 1, 16)
      run_keys("mie")
      assert_equal(selection_texts(), { "1" }, "mie should select inside the table entry")
    end,
  },
  {
    name = "mai and mii use indentation level textobject",
    run = function()
      reset_case({
        "if foo then",
        "  if bar then",
        "    baz()",
        "    qux()",
        "  end",
        "end",
      }, "lua", 3, 4)
      run_keys("mai")
      assert_equal(selection_texts(), { "    baz()\n    qux()" }, "mai should select the current indentation block")

      reset_case({
        "if foo then",
        "  if bar then",
        "    baz()",
        "    qux()",
        "  end",
        "end",
      }, "lua", 3, 4)
      run_keys("mii")
      assert_equal(selection_texts(), { "    baz()\n    qux()" }, "mii should select inside the current indentation block")
    end,
  },
  {
    name = "indentation textobjects keep backward ranges and stop at a trailing blank row",
    run = function()
      reset_case({ "header", "    \u{0301}x", "\tTAG\0界", "", "tail" }, "text", 3, 1)
      vim.bo.tabstop = 4
      vim.bo.shiftwidth = 4
      vim.bo.vartabstop = ""
      run_keys("mii")
      assert_equal(helix.current_selection():texts(), { "    \u{0301}x\n\tTAG\0界" },
        "mii should count all leading spaces, including one followed by a combining mark")

      vim.bo.vartabstop = "2,2"
      helix.flip_selection_direction()
      run_keys("mai")
      assert_equal(helix.current_selection():texts(), { "    \u{0301}x\n\tTAG\0界\n" },
        "mai should end at the blank row's start and measure tabs at fixed tab stops")
      assert_equal(helix.primary_range():direction(), -1, "mai should preserve a backward range")
    end,
  },
  {
    name = "mii respects markdown two-space list indentation",
    run = function()
      reset_case({
        "- Improve Kitty",
        "  - Scratchpads",
        "  - Motion that yanks filepaths and urls",
        "  - Look into whether or not a Tmux vim mode where you can move around is possible, or",
        "    if CTRL+SHIFT+E to explore the scrollback is all we can do",
      }, "markdown", 2, 4)
      run_keys("mii")
      assert_equal(selection_texts(), {
        "  - Scratchpads\n  - Motion that yanks filepaths and urls\n  - Look into whether or not a Tmux vim mode where you can move around is possible, or\n    if CTRL+SHIFT+E to explore the scrollback is all we can do",
      }, "mii should select the inner markdown list items instead of the whole document")
    end,
  },
  {
    name = "mag selects whole hunk",
    run = function()
      reset_case({ "one", "two", "three", "four" }, "text", 2, 1)
      local signs = require("gitsigns")
      local original = signs.get_hunks
      signs.get_hunks = function()
        return { { added = { start = 2, count = 2 } } }
      end
      local ok, err = pcall(run_keys, "mag")
      signs.get_hunks = original
      assert(ok, err)
      assert_equal(selection_texts(), { "two\nthree\n" }, "mag should select the entire hunk, not just the current line")
    end,
  },
  {
    name = "mam no-op without surrounding pair",
    run = function()
      reset_case({ "some text here" }, "text", 1, 7)
      run_keys("mam")
      assert_equal(selection_texts(), {}, "mam should do nothing without a pair")
    end,
  },
  {
    name = "mim rust string ts",
    run = function()
      reset_case({ 'fn main() {func("string");}' }, "rust", 1, 20)
      run_keys("mim")
      assert_equal(selection_texts(), { "string" }, "rust mim should select string contents")
    end,
  },
  {
    name = "mim handles unicode before pair on line",
    run = function()
      reset_case({ "axiom OperationPtr.dominates (op₁ op₂ : OperationPtr) (ctx : WfIRContext OpInfo) : Prop" }, "text", 1, 38)
      run_keys("mim")
      assert_equal(selection_texts(), { "op₁ op₂ : OperationPtr" }, "mim should select inside the first pair even with unicode earlier on the line")
    end,
  },
  {
    name = "mim handles unicode pair contents on lean style line",
    run = function()
      reset_case({
        "def OperationPtr.strictlyDominates (op₁ op₂ : OperationPtr) (ctx : WfIRContext OpInfo) : Prop :=",
      }, "text", 1, 45)
      run_keys("mim")
      assert_equal(selection_texts(), { "op₁ op₂ : OperationPtr" }, "mim in the space between op₁ and op₂ should stay inside the first pair")
    end,
  },
  {
    name = "treesitter seed range consumes the full unicode cell",
    run = function()
      reset_case({ "local α = 1" }, "lua", 1, 6)
      run_keys("maz")
      assert_equal(selection_texts(), { "α = 1" }, "maz should resolve the syntax node under a unicode character")
    end,
  },
  {
    name = "mm ignores plain backticks",
    run = function()
      reset_case({ "- Figure out `direnv` + `lorri` and add support" }, "text", 1, 14)
      run_keys("mm")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 14 }, "first mm should leave the cursor in place")
      run_keys("mm")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 14 }, "second mm should also leave the cursor in place")
    end,
  },
  {
    name = "mim mam mim mam ts mix",
    run = function()
      reset_case({ 'fn main() {func("string");}' }, "rust", 1, 20)
      run_keys({ "mim", "mam", "mim", "mam" })
      assert_equal(selection_texts(), { '("string")' }, "mixed ts sequence should climb through structure")
    end,
  },
  {
    name = "mm rust string quotes",
    run = function()
      reset_case({ 'fn foo() -> &\'static str { "(hello world)" }' }, "rust", 1, 38)
      run_keys("mm")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 41 }, "mm should jump to closing quote in rust string")
      run_keys("mm")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 27 }, "second mm should jump back to opening quote")
    end,
  },
  {
    name = "plain fallback crosses lines",
    run = function()
      reset_case({ "before (", "text", ") after" }, "text", 2, 1)
      run_keys({ "mm", "mm" })
      assert_equal(vim.api.nvim_win_get_cursor(0), { 1, 7 }, "plaintext mm should match across lines")
    end,
  },
  {
    name = "mm matches pattern arguments and their enclosing match block",
    run = function()
      local lines = {
        "fn foo(bar: Option<usize>) -> usize {",
        "    match bar {",
        "        Some(bar) => bar,",
        "        None => 42,",
        "    }",
        "}",
      }
      reset_case(lines, "rust", 3, 13)
      run_keys("mm")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 3, 16 }, "mm inside Some(bar) should reach the argument's closing paren")
      run_keys("mm")
      assert_equal(vim.api.nvim_win_get_cursor(0), { 3, 12 }, "mm should jump back to the argument's opening paren")

      reset_case(lines, "rust", 3, 8)
      run_keys({ "mm", "mm" })
      assert_equal(vim.api.nvim_win_get_cursor(0), { 2, 14 }, "mm from Some should find the enclosing match brace")
    end,
  },
  {
    name = "md failure leaves multicursor state intact",
    run = function()
      reset_case({ "plain text", "plain text" }, "text", 1, 3)
      helix.copy_selection_on_adjacent_line(1)
      run_keys("md(")
      assert_equal(current_lines(), { "plain text", "plain text" }, "md( should not edit when not found")
      assert_equal(secondary_cursor_count(), 1, "multicursor state should remain")
    end,
  },
  {
    name = "ms surrounds point selections for multiple cursors",
    run = function()
      reset_case({ "a", "b" }, "text", 1, 0)
      helix.copy_selection_on_adjacent_line(1)
      run_keys("ms(")
      assert_equal(current_lines(), { "(a)", "(b)" }, "ms( should surround the selected cell at each cursor")
    end,
  },
  {
    name = "ms preserves unicode-aware selection bounds",
    run = function()
      reset_case({ "∀x" }, "text", 1, 0)
      run_keys("ms(")
      assert_equal(current_lines(), { "(∀)x" }, "ms( should surround the complete unicode cell")
      assert_equal(selection_texts(), { "(∀)" }, "ms( should select only the surrounded unicode cell")

      reset_case({ "∀x" }, "text", 1, 3)
      run_keys("ms[")
      assert_equal(current_lines(), { "∀[x]" }, "ms[ should surround a cell after unicode text")
      assert_equal(selection_texts(), { "[x]" }, "ms[ should keep selection bounds correct after unicode text")
    end,
  },
  {
    name = "surround edits use unicode-aware byte ranges",
    run = function()
      reset_case({ "∀(thing)" }, "text", 1, 4)
      run_keys("md(")
      assert_equal(current_lines(), { "∀thing" }, "md( should delete delimiters after unicode text")

      reset_case({ "∀(thing)" }, "text", 1, 4)
      run_keys("mr([")
      assert_equal(current_lines(), { "∀[thing]" }, "mr([ should replace delimiters after unicode text")
    end,
  },
  {
    name = "ms surrounds ranged and multiline selections while preserving direction",
    run = function()
      reset_case({ "alpha beta" }, "text", 1, 0)
      helix.select_whole_buffer()
      helix.select_regex_matches("alpha")
      helix.flip_selection_direction()
      run_keys("ms[")
      assert_equal(current_lines(), { "[alpha] beta" }, "ms[ should surround the complete range")
      assert_equal(selection_texts(), { "[alpha]" }, "the surrounding pair should become selected")
      local entry = helix.primary_range()
      assert(entry:anchor_cell()[2] > entry:cursor()[2], "surround add should preserve a backward range")

      reset_case({ "alpha", "beta" }, "text", 1, 0)
      helix.select_whole_buffer()
      run_keys("ms{")
      assert_equal(current_lines(), { "{alpha", "beta}" }, "ms{ should surround a multiline range")
      assert_equal(selection_texts(), { "{alpha\nbeta}" }, "the multiline result should stay selected")
    end,
  },
  {
    name = "surround deletion is atomic when one cursor has no matching pair",
    run = function()
      reset_case({ "(a)", " b " }, "text", 1, 1)
      helix.copy_selection_on_adjacent_line(1)
      run_keys("md(")
      assert_equal(current_lines(), { "(a)", " b " }, "a mixed valid and invalid surround set should not partially edit")
      assert_equal(secondary_cursor_count(), 1, "an atomic failure should preserve every cursor")
    end,
  },
  {
    name = "surround deletion preserves a backward selection",
    run = function()
      reset_case({ "(  )" }, "text", 1, 1)
      helix.select_whole_buffer()
      helix.select_regex_matches("  ")
      helix.flip_selection_direction()
      run_keys("mdm")
      assert_equal(current_lines(), { "  " }, "mdm should remove the surrounding delimiters")
      assert_equal(selection_texts(), { "  " }, "mdm should preserve the selected contents")
      local entry = helix.primary_range()
      assert(entry:anchor_cell()[2] > entry:cursor()[2], "mdm should preserve backward direction")
    end,
  },
}

table.insert(cases, {
  name = "mim multiple cursors shared outer pair",
  run = function()
    reset_case({ "(so (many (good) text) here", "so (many (good) text) here)" }, "text", 1, 24)
    helix.copy_selection_on_adjacent_line(1)
    run_keys("mim")
    assert_equal(selection_texts(), { "so (many (good) text) here\nso (many (good) text) here" }, "mim should support multiple cursors")
  end,
})

for _, case in ipairs(cases) do
  case.run()
end

print("match-tests-ok")
