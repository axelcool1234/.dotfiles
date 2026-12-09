return {
  cmd = { 'nu', '--lsp' },
  filetypes = { 'nu' },
  -- Nu uses workspace folders for references and renames across files.
  root_markers = { { '.git', '.jj' } },
}
