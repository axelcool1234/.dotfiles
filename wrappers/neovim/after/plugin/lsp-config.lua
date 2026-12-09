local capabilities = require('cmp_nvim_lsp').default_capabilities()

vim.lsp.config('*', {
  capabilities = capabilities,
})

vim.lsp.enable('nixd')
vim.lsp.enable('nushell')
vim.lsp.enable('clangd')
vim.lsp.enable('lua_ls')
vim.lsp.enable('ts_ls')
vim.lsp.enable('glas')
