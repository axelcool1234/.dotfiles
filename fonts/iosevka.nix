let
  featureSets = {
    contextual = [
      "+calt"
      "-dlig"
    ];
    # The two sets overlap. Discretionary includes the broader general-purpose coverage.
    discretionary = [
      "-calt"
      "+dlig"
    ];
  }
  //
    builtins.mapAttrs
      (_: tag: [
        "-calt"
        "-dlig"
        "+${tag}"
      ])
      {
        cLike = "CLIK";
        coq = "COQX";
        dafny = "DFNY";
        elm = "ELMX";
        erlang = "ERLA";
        fsharp = "FSHP";
        fstar = "FSTA";
        haskell = "HSKL";
        idris = "IDRS";
        javascript = "JSPT";
        julia = "JLIA";
        matlab = "MTLB";
        ml = "MLXX";
        php = "PHPX";
        purescript = "PURS";
        raku = "RAKU";
        swift = "SWFT";
        verilog = "VRLG";
        wolfram = "WFLM";
      };

  standard = {
    family = "Iosevka";
    size = 10;
    packageAttrPath = [ "iosevka-bin" ];
    features = featureSets.discretionary;
  };
in
{
  inherit featureSets;

  variants = {
    inherit standard;
    term = standard // {
      family = "Iosevka Term";
    };
  };

  styles =
    builtins.mapAttrs
      (_: weight: {
        upright = weight;
        italic = "${weight} Italic";
        oblique = "${weight} Oblique";
      })
      {
        thin = "Thin";
        extraLight = "Extralight";
        light = "Light";
        medium = "Medium";
        semiBold = "Semibold";
        bold = "Bold";
        extraBold = "Extrabold";
        heavy = "Heavy";
      }
    // {
      regular = {
        upright = "Regular";
        italic = "Italic";
        oblique = "Oblique";
      };
    };
}
