zellijPkgs:

zellijPkgs.zellij.override {
  zellij-unwrapped = zellijPkgs.zellij-unwrapped.overrideAttrs (old: {
    # Zellij's argument parser rejects --token-name with both creation commands.
    # Remove when the pinned package fixes https://github.com/zellij-org/zellij/issues/4976.
    patches = (old.patches or [ ]) ++ [ ./patches/web-token-name.patch ];
  });
}
