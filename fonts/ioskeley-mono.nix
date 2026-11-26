let
  iosevka = import ./iosevka.nix;
  standard = {
    family = "Ioskeley Mono";
    size = 10;
    packageAttrPath = [
      "ioskeley-mono"
      "standard"
    ];
    features = iosevka.featureSets.discretionary;
  };
in
{
  inherit (iosevka) featureSets;

  variants = {
    inherit standard;
    term = standard // {
      family = "Ioskeley Mono Term";
      packageAttrPath = [
        "ioskeley-mono"
        "term"
      ];
    };
  };

  styles = builtins.mapAttrs (_: style: removeAttrs style [ "oblique" ]) iosevka.styles // {
    semiLight = {
      upright = "SemiLight";
      italic = "SemiLight Italic";
    };
  };
}
