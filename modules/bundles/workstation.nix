{ self, ... }:
{
  imports = [
    self.features.desktop                 # Compositor + desktop shell
    self.features.graphical-applications  # GUI applications
    self.features.environment             # Shell + CLI applications
    self.features.sound                   # Audio
    self.features.printing                # Printing
    self.features.dirs                    # Standard directories
    self.features.theming                 # Theming
    self.features.fonts                   # Fonts
    self.features.grub                    # Bootloader
    self.features.bluetooth               # Bluetooth
    self.features.power                   # Power management

    ({ baseVars, pkgs, ... }: {
      # Direnv sources this library for the user, so existing `use flake` and
      # `use nix` projects get cached dev shells and garbage-collection roots.
      hjem.users.${baseVars.username}.xdg.config.files."direnv/lib/nix-direnv.sh".source =
        "${pkgs.nix-direnv}/share/nix-direnv/direnvrc";
    })
  ];
}
