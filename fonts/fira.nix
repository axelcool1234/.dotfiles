let
  ligatureFeatures = {
    contextual = [ "+calt" ];
    regexpOperators = [ "+ss07" ];
    compoundAssignments = [ "+ss09" ];
    letterLigatures = [ "+ss10" ];
    reverseLessEqual = [ "+cv21" ]; # =<
    slashEqual = [ "+cv24" ]; # /=
    dotHyphen = [ "+cv25" ]; # .-
    colonHyphen = [ "+cv26" ]; # :-
    emptyBrackets = [ "+cv27" ]; # []
    nimPragmas = [ "+cv28" ]; # {. .}
    dotEqual = [ "+cv32" ]; # .=
  };

  code = {
    family = "Fira Code";
    size = 10;
    packageAttrPath = [ "fira-code" ];
    features = builtins.concatLists (builtins.attrValues ligatureFeatures);
  };
in
{
  featureSets = ligatureFeatures // {
    horizontalComparisons = [ "+ss02" ];
    spacedEquality = [ "+ss08" ];
    lessEqualArrow = [ "+cv20" ];
    reverseLessEqualHorizontal = [ "+cv22" ];
    dottedZero = [ "+zero" ];
    oldStyleNumbers = [ "+onum" ];
  };

  variants = {
    inherit code;

    codeNerdMono = code // {
      family = "FiraCode Nerd Font Mono";
      packageAttrPath = [
        "nerd-fonts"
        "fira-code"
      ];
      postscriptName = "FiraCodeNFM-Reg";
    };

    sans = {
      family = "Fira Sans";
      size = 11;
      packageAttrPath = [ "fira" ];
    };
  };

  styles = {
    light.upright = "Light";
    regular.upright = "Regular";
    medium.upright = "Medium";
    semiBold.upright = "SemiBold";
    bold.upright = "Bold";
  };

  nerdMonoStyles = {
    retina.upright = "Retina";
  };
}
