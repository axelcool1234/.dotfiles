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

structure SubtermView where
  start : Nat
  stop : Nat
  type : String
  reusable : Bool
  deriving ToJson

structure ReductionView where
  text : String
  subterms : Array SubtermView
  changed : Bool
  deriving ToJson

def display (e : Expr) : MetaM String := do
  return (← ppExpr (← instantiateMVars e)).pretty

private def reduceHeadProjection (e : Expr) : MetaM (Option Expr) := do
  let some value ← reduceProj? e.getAppFn | return none
  return some (mkAppN value e.getAppArgs).headBeta

private def reduceHeadStep (e : Expr) : MetaM (Option Expr) := do
  let e := e.consumeMData
  if let .letE _ _ value body _ := e.getAppFn then
    return some (mkAppN (body.instantiate1 value) e.getAppArgs)
  let beta := e.headBeta
  if beta != e then return some beta
  if let some result ← reduceHeadProjection e then return some result
  if let some result ← reduceRecMatcher? e then return some result
  let some unfolded ← unfoldDefinition? e | return none
  return some ((← reduceHeadProjection unfolded).getD unfolded)

private def reduceStep (expression : Expr) : MetaM (Option Expr) := do
  let original ← display expression
  let mut current := expression
  for _ in [:8] do
    let some next ← reduceHeadStep current | return none
    if next == current then return none
    if (← display next) != original then return some next
    current := next
  return none

private structure SubtermState where
  offset : Nat := 0
  subterms : Array SubtermView := #[]

private def termInfo? : Info → Option TermInfo
  | .ofTermInfo info => some info
  | .ofDelabTermInfo info => some info.toTermInfo
  | _ => none

open Lean.Widget in
private partial def collectSubterms (infos : SubExpr.PosMap Info) (outerScope : LocalContext) :
    TaggedText (Nat × Nat) → StateRefT SubtermState MetaM Unit
  | .text text => modify fun state => { state with offset := state.offset + text.length }
  | .append parts => parts.forM (collectSubterms infos outerScope)
  | .tag (tag, _) child => do
    let start := (← get).offset
    collectSubterms infos outerScope child
    let state ← get
    if state.offset == start || state.subterms.size >= 160 then return
    let some info := (infos.get? tag).bind termInfo? | return
    let view ← liftM <| withLCtx info.lctx {} do
      try
        let expr ← instantiateMVars info.expr
        let type ← instantiateMVars (← inferType expr)
        let free := collectFVars (collectFVars {} expr) type
        let reusable := !expr.hasExprMVar && !type.hasExprMVar &&
          free.fvarIds.all (fun id => (outerScope.find? id).isSome)
        return some { start, stop := state.offset, type := ← display type, reusable : SubtermView }
      catch _ => return none
    if let some view := view then
      modify fun state => { state with subterms := state.subterms.push view }

private def describeReduction (expression : Expr) (mode : String) : MetaM (Option ReductionView) := do
  let reduced ← match mode with
    | "step" => reduceStep expression
    | "reduce" => some <$> Meta.reduce expression (explicitOnly := false) (skipTypes := false)
    | _ => return none
  let value := reduced.getD expression
  let printed ← ppExprWithInfos value
  let tagged := Widget.TaggedText.prettyTagged printed.fmt
  let text := tagged.stripTags
  let subterms ← if text.length <= 32768 then
      pure (← (collectSubterms printed.infos (← getLCtx) tagged).run {}).2.subterms
    else pure #[]
  return some { text, subterms, changed := value != expression }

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
      let reduction ← describeReduction expression mode
      return [
        ("ok", toJson true),
        ("term", toJson (← display expression)),
        ("source", toJson source),
        ("type", toJson type),
        ("application", toJson application),
        ("reduced", toJson (reduction.map (·.text))),
        ("reduction", toJson reduction)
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
