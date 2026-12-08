-- Compiled immediately after Worker.lean with the lesson's toolchain.
open Lean Elab Command

namespace TypeWorkbench

private def markerPrefix := "-- workbench: "

private def markerBefore (input : Parser.InputContext) (start previousEnd : String.Pos.Raw) : Option String := do
  let line := (input.fileMap.toPosition start).line
  guard (line >= 2)
  let markerStart ← input.fileMap.positions[line - 2]?
  let lineStart ← input.fileMap.positions[line - 1]?
  let source := input.fileMap.source
  guard (previousEnd <= markerStart && (lineStart.extract source start).trimAscii.isEmpty)
  return (← (markerStart.extract source lineStart).trimAscii.toString.dropPrefix? markerPrefix).toString

private def readLabel (rest : String) : IO String := do
  let label ← IO.ofExcept (Json.parse rest >>= fromJson? (α := String))
  if label.trimAscii.isEmpty then throw (IO.userError "A workbench label cannot be empty.")
  return label

private def termSource (input : String) (term : Syntax) : String :=
  term.getRange?.map (fun range => range.start.extract input range.stop) |>.getD ""

private structure LessonProbe where
  term : String
  argument : Option String := none
  mode : String := "check"
  deriving FromJson, ToJson

private structure LessonCard where
  id : String
  label : String
  term : String
  deriving ToJson

private def focusProbe (input : String) (term : TSyntax `term) (mode : String) : LessonProbe := Id.run do
  let single := { term := termSource input term, mode }
  let app := Lean.Parser.Term.dropParens term
  unless app.isOfKind ``Lean.Parser.Term.app do return single
  let some arg := app[1].getArgs.back? | return single
  if arg.isOfKind ``Lean.Parser.Term.namedArgument || arg.isOfKind ``Lean.Parser.Term.ellipsis then
    return single
  let some start := app.getPos? | return single
  let some stop := arg.getPos? | return single
  let fn := (start.extract input stop).trimAsciiEnd.toString
  return { term := fn, argument := some (termSource input arg), mode }

private def printDiagnostics (log : MessageLog) (includeInfo := false) : IO Unit := do
  for message in log.toList do
    if includeInfo || message.severity != .information then
      IO.println (← message.toJson).compress

private def inspectInScope (input : Parser.InputContext) (state : Frontend.State)
    (action : CommandElabM Unit) : IO MessageLog := do
  let state := { state with commandState := { state.commandState with messages := {} } }
  let (_, final) ← ((Frontend.runCommandElabM action).run { inputCtx := input }).run state
  return final.commandState.messages

def runLesson (source path request : String) : IO Unit := do
  let file : System.FilePath := path
  let title := (file.withExtension "").fileName.getD "Lean Type Workbench"
  let moduleName ← Lean.moduleNameOfFileName file none <|> pure (Name.mkSimple title)
  let input := Parser.mkInputContext source path
  let (header, parserState, messages) ← Parser.parseHeader input
  let opts := Elab.async.set {} false
  let (env, messages) ← Elab.processHeader header opts messages input (mainModule := moduleName)
  let initial : Frontend.State := {
    parserState, cmdPos := parserState.pos, commandState := Command.mkState env messages opts
  }
  if messages.hasErrors then
    printDiagnostics messages
    return
  let mut state := initial
  let mut previousEnd := header.raw.getTailPos?.getD 0
  let mut cards : Array LessonCard := #[]
  let mut focus : Option (LessonProbe × TSyntax `term) := none
  let mut lastCard : Option (String.Pos.Raw × Frontend.State) := none
  let mut focusScope : Option (String.Pos.Raw × Frontend.State) := none
  repeat
    let (done, next) ← ((Frontend.processCommand).run { inputCtx := input }).run state
    if done then
      if !request.isEmpty then
        printDiagnostics state.commandState.messages
        let probe : LessonProbe ← IO.ofExcept (Json.parse request >>= fromJson?)
        printDiagnostics (← inspectInScope input state (inspectSource "probe" probe.mode probe.term probe.argument)) true
        return
      printDiagnostics next.commandState.messages
      break
    if request.isEmpty then
      let command := next.commands.back!
      if let some start := command.getPos? then
        if let some marker := (markerBefore input start previousEnd).filter (!·.startsWith "title ") then
          let `(#check $term) := command |
            throw (IO.userError "Place a workbench card or focus marker immediately above a `#check` command.")
          if let some label := marker.dropPrefix? "card " then
            if cards.size >= 100 then throw (IO.userError "The lesson can contain up to 100 cards.")
            let label ← readLabel label.toString
            cards := cards.push { id := s!"card-{cards.size + 1}", label, term := termSource source term }
            lastCard := some (start, state)
          else if #["focus", "focus step", "focus reduce"].contains marker then
            if focus.isSome then throw (IO.userError "The lesson can contain one focus marker.")
            let mode := (marker.dropPrefix? "focus ").map (·.toString) |>.getD "check"
            focus := some (focusProbe source term mode, term)
            focusScope := some (start, state)
          else
            throw (IO.userError s!"Unknown workbench marker: {marker}")
      previousEnd := command.getTailPos?.getD previousEnd
    state := next
  let title ← match ((source.splitOn "\n").head!.trimAscii.toString).dropPrefix? (markerPrefix ++ "title ") with
    | some label => readLabel label.toString
    | none => pure title
  let anchor := focusScope <|> lastCard
  let context := anchor.map (fun (start, _) => (0 : String.Pos.Raw).extract source start) |>.getD source
  IO.println <| "LEAN_WORKBENCH_LESSON " ++ (Json.mkObj [
    ("title", toJson title), ("context", toJson context), ("cards", toJson cards), ("focus", toJson (focus.map Prod.fst))
  ]).compress
  let scope := anchor.map Prod.snd |>.getD state
  let diagnostics ← inspectInScope input scope do
    for card in cards do
      inspectSource card.id "check" card.term none
    if let some (focus, term) := focus then
      inspectTerm "focus" focus.mode focus.argument.isSome (some (termSource source term)) (pure term)
  printDiagnostics diagnostics

end TypeWorkbench

unsafe def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "Expected the lesson path.")
  let job ← IO.ofExcept (Json.parse (← (← IO.getStdin).readToEnd))
  let source ← IO.ofExcept (job.getObjValAs? String "source")
  let request ← IO.ofExcept (job.getObjValAs? String "request")
  Lean.enableInitializersExecution
  TypeWorkbench.runLesson source path request
