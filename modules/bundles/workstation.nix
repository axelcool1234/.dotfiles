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

    ({ lib, ... }: {
      services.lorri.enable = true;

      # Lorri 1.7.1 binds its own socket when it starts. Start the daemon with the
      # user session so the first direnv request reaches the listener it owns.
      systemd.user.sockets.lorri.enable = false;
      systemd.user.services.lorri = {
        # The display-manager account has /var/empty as its home. Lorri needs
        # a writable cache, so skip the greeter's user manager.
        unitConfig.ConditionUser = "!greeter";
        wantedBy = [ "default.target" ];
        requires = lib.mkForce [ ];
        after = lib.mkForce [ ];
      };
    })
  ];
}
