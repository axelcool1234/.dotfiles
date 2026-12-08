local settings = vim.env.DOTFILES_NIXD_SETTINGS

return {
  cmd = function(dispatchers, config)
    -- Match Helix so nixd can resolve relative paths in its Nix expressions.
    return vim.lsp.rpc.start({ 'nixd' }, dispatchers, { cwd = config.root_dir })
  end,
  filetypes = { 'nix' },
  root_markers = {
    'flake.nix',
    'flake.lock',
    'shell.nix',
    'default.nix',
    '.git',
  },
  settings = {
    nixd = settings and vim.json.decode(settings) or { formatting = { command = { 'nixfmt' } } },
  },
}
