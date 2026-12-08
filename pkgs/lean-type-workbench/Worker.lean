import Lean

open Lean Elab Command Meta

namespace TypeWorkbench

structure TypeView where
  text : String
  domain : Option String := none
  codomain : Option String := none
  binder : Option String := none
  deriving ToJson

structure Assignment where
  parameter : String
  value : String
  deriving ToJson

structure ApplicationView where
  input : TypeView
  functionType : TypeView
  assignments : Array Assignment
  deriving ToJson

def display (e : Expr) : MetaM String := do
  return (← ppExpr (← instantiateMVars e)).pretty

def describeType (e : Expr) : MetaM TypeView := do
  let text ← display e
  let .forallE name domain body info ← instantiateMVars e | return { text }
  let domainText ← display domain
  withLocalDecl name info domain fun localVar => do
    return {
      text
      domain := some domainText
      codomain := some (← display (body.instantiate1 localVar))
      binder := if body.hasLooseBVars then some name.eraseMacroScopes.toString else none
    }

def describeApplication (result : Expr) : MetaM (Option ApplicationView) := do
  let .app callable argument := result.consumeMData | return none
  let callableType ← inferType callable
  let .forallE lastName _ lastResult lastInfo ← whnf callableType | return none
  unless lastInfo == .default do return none
  let mut head := callable.getAppFn
  let mut assignments := #[]
  for arg in callable.getAppArgs do
    let .forallE name _ _ info ← whnf (← inferType head) | break
    if info == .implicit || info == .strictImplicit then
      let value ← display arg
      assignments := assignments.push { parameter := name.eraseMacroScopes.toString, value }
    head := mkApp head arg
  if lastResult.hasLooseBVars then
    assignments := assignments.push {
      parameter := lastName.eraseMacroScopes.toString
      value := ← display argument
    }
  return some {
    input := ← describeType (← inferType argument)
    functionType := ← describeType callableType
    assignments
  }

open Lean.Parser in
def parseTerm (source : String) : CommandElabM (TSyntax `term) := do
  let env ← getEnv
  let scope ← getScope
  let input := mkInputContext source "<workbench term>"
  let parser := andthenFn whitespace (categoryParserFnImpl `term)
  let state := parser.run input {
    env, options := scope.opts, currNamespace := scope.currNamespace, openDecls := scope.openDecls
  } (getTokenTable env) (mkParserState source)
  unless state.allErrors.isEmpty do throwError "{state.toErrorMsg input}"
  unless input.atEnd state.pos do
    throwError "{(state.mkError "end of input").toErrorMsg input}"
  return ⟨state.stxStack.back⟩

def emit (key : String) (fields : List (String × Json)) : CommandElabM Unit := do
  IO.println ("LEAN_WORKBENCH " ++ (Json.mkObj (("id", toJson key) :: fields)).compress)

def inspectTerm (key mode : String) (showApplication : Bool) (source : Option String)
    (parse : CommandElabM (TSyntax `term)) : CommandElabM Unit := do
  try
    let term ← parse
    let fields ← runTermElabM fun _ => Term.withoutErrToSorry do
      let expression ← Term.elabTermAndSynthesize term none
      let expression ← instantiateMVars expression
      if expression.hasSorry then throwError "Lean recovered with a `sorry` placeholder."
      let type ← describeType (← inferType expression)
      let application ← if showApplication then describeApplication expression else pure none
      let reduced ← if mode == "reduce" then
          some <$> (display (← Meta.reduce expression (explicitOnly := false) (skipTypes := false)))
        else pure none
      return [
        ("ok", toJson true),
        ("term", toJson (← display expression)),
        ("source", toJson source),
        ("type", toJson type),
        ("application", toJson application),
        ("reduced", toJson reduced)
      ]
    emit key fields
    if mode == "evaluate" then
      elabCommand (← `(#eval $term))
  catch reason =>
    emit key [("ok", toJson false), ("error", toJson (← reason.toMessageData.toString))]

def inspectSource (key mode source : String) (argument : Option String) : CommandElabM Unit :=
  inspectTerm key mode argument.isSome none do
    let function ← parseTerm source
    match argument with
    | some argument =>
      let argument ← parseTerm argument
      `(($function) ($argument))
    | none => pure function

syntax (name := workbenchInspect) "#workbench_inspect " str str str (str)? : command

@[command_elab workbenchInspect] def inspect : CommandElab := fun stx => do
  let `(#workbench_inspect $key:str $mode:str $source:str $[$argument:str]?) := stx
    | throwUnsupportedSyntax
  inspectSource key.getString mode.getString source.getString (argument.map TSyntax.getString)

end TypeWorkbench
