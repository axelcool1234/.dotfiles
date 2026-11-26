{
  variants = {
    emoji = {
      family = "Noto Color Emoji";
      packageAttrPath = [ "noto-fonts-color-emoji" ];
    };

    symbols = {
      family = "Symbols Nerd Font Mono";
      packageAttrPath = [
        "nerd-fonts"
        "symbols-only"
      ];
    };
  };
}
