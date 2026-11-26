{
  hostVars,
  lib,
  pkgs,
  self,
  ...
}:
let
  cfg = hostVars.fonts;

  packageAttrPaths = lib.unique (
    lib.filter (path: path != null) (map (font: font.packageAttrPath) (builtins.attrValues cfg))
  );

  catalogFonts = lib.concatMap (family: builtins.attrValues family.variants) (
    builtins.attrValues self.fontCatalog
  );

  # Desktop selections set the Fontconfig defaults. Kitty applies its own
  # feature list, which can differ for the same family.
  featuresByFamily = builtins.listToAttrs (
    map (font: lib.nameValuePair font.family (font.features or [ ])) (
      [
        cfg.monospace
        cfg.ui
      ]
      ++ catalogFonts
    )
  );

  featureRules = lib.concatStrings (
    lib.mapAttrsToList (family: features: ''
      <match target="font">
        <test name="family" qual="any"><string>${lib.escapeXML family}</string></test>
        <edit name="fontfeatures" mode="append">
          ${lib.concatMapStringsSep "\n    " (
            feature: "<string>${lib.escapeXML feature}</string>"
          ) features}
        </edit>
      </match>
    '') (lib.filterAttrs (_: features: features != [ ]) featuresByFamily)
  );
in
{
  config = {
    fonts.packages = map (path: lib.getAttrFromPath path pkgs) packageAttrPaths;

    fonts.fontconfig.confPackages = [
      (pkgs.writeTextDir "etc/fonts/conf.d/66-dotfiles-font-features.conf" ''
        <?xml version="1.0"?>
        <!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
        <fontconfig>
        ${featureRules}</fontconfig>
      '')
    ];

    fonts.fontconfig.defaultFonts = {
      serif = [ cfg.ui.family ];
      sansSerif = [ cfg.ui.family ];
      monospace = lib.unique [
        cfg.monospace.family
        cfg.symbols.family
      ];
      emoji = [ cfg.emoji.family ];
    };
  };
}
