{
  variants = {
    standard = {
      family = "JetBrains Mono";
      size = 11;
      packageAttrPath = [ "jetbrains-mono" ];
    };

    nerdMono = {
      family = "JetBrainsMono Nerd Font Mono";
      size = 10;
      packageAttrPath = [
        "nerd-fonts"
        "jetbrains-mono"
      ];
      postscriptName = "JetBrainsMonoNFM-Regular";
    };
  };
}
