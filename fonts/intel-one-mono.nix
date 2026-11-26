let
  featureSets = {
    operators = [ "+ss01" ];
    comparisonArrows = [ "+ss02" ];
    www = [ "+ss03" ];
    raisedColonWithNumbers = [ "+ss11" ];
    raisedColon = [ "+ss12" ];
  };
in
{
  inherit featureSets;

  variants.standard = {
    family = "Intel One Mono";
    size = 10;
    packageAttrPath = [ "intel-one-mono" ];
    features = featureSets.operators ++ featureSets.comparisonArrows ++ featureSets.www;
  };

  styles = {
    light = {
      upright = "Light";
      italic = "Light Italic";
    };
    regular = {
      upright = "Regular";
      italic = "Italic";
    };
    medium = {
      upright = "Medium";
      italic = "Medium Italic";
    };
    bold = {
      upright = "Bold";
      italic = "Bold Italic";
    };
  };
}
