import Lean
import Std.Http

open Lean Std Async Std.Http
open System (FilePath)

namespace TypeWorkbench

structure Card where
  id : String
  label : String
  term : String
  deriving FromJson, ToJson

structure Probe where
  term : String
  argument : Option String := none
  mode : String := "check"
  deriving ToJson

structure Session where
  title : String := "Lean Type Workbench"
  imports : Array String := #[]
  context : String := ""
  cards : Array Card := #[]
  focus : Option Probe := none
  deriving ToJson

structure RequestProbe extends Probe where
  revision : Nat

def fieldOr [FromJson α] (json : Json) (key : String) (fallback : α) : Except String α :=
  match json.getObjVal? key with
  | .ok value => (fromJson? value).mapError (fun reason => s!"{key}: {reason}")
  | .error _ => pure fallback

instance : FromJson Probe where
  fromJson? json := do
    return {
      term := ← json.getObjValAs? String "term"
      argument := ← fieldOr json "argument" none
      mode := ← fieldOr json "mode" "check"
    }

instance : FromJson Session where
  fromJson? json := do
    let _ ← json.getObj?
    return {
      title := ← fieldOr json "title" "Lean Type Workbench"
      imports := ← fieldOr json "imports" #[]
      context := ← fieldOr json "context" ""
      cards := ← fieldOr json "cards" #[]
      focus := ← fieldOr json "focus" none
    }

instance : FromJson RequestProbe where
  fromJson? json := do
    return { toProbe := ← fromJson? json, revision := ← json.getObjValAs? Nat "revision" }

structure Settings where
  session : FilePath := ""
  project : FilePath := "."
  port : UInt16 := 7410
  timeout : Nat := 20

structure Runner where
  worker : String
  lessonWorker : Option FilePath
  cwd : FilePath
  command : String
  initialArgs : Array String
  timeout : Nat

structure Batch where
  results : Array Json := #[]
  diagnostics : Array Json := #[]
  exitCode : Nat := 0
  deriving ToJson

structure Snapshot where
  revision : Nat := 0
  status : String := "checking"
  session : Option Session := none
  batch : Batch := {}
  error : Option String := none
  deriving ToJson

def exampleSession : Session := {
  title := "Functor application"
  context := "universe u v\nvariable {F : Type u → Type v} [Functor F] {β : Type u}"
  cards := #[
    ⟨"map", "Functor.map", "@Functor.map F _"⟩,
    ⟨"cons", "List.cons", "@List.cons β"⟩,
    ⟨"dependent", "Dependent function", "fun (n : Nat) (i : Fin n) => i"⟩,
    ⟨"three", "3", "(3 : Nat)"⟩,
    ⟨"list", "Map over a list", "List.map Nat.succ [1, 2, 3]"⟩
  ]
  focus := some { term := "@Functor.map F _", argument := some "@List.cons β" }
}

def validModuleName (name : String) : Bool :=
  (name.splitOn ".").all fun part =>
    match part.toList with
    | [] => false
    | first :: rest =>
      (first.isAlpha || first == '_') &&
        rest.all (fun c => c.isAlphanum || c == '_' || c == '\'')

def validateProbe (p : Probe) : Except String Unit := do
  unless #["check", "step", "reduce", "evaluate"].contains p.mode do
    throw "Mode must be check, step, reduce, or evaluate."
  for term in #[p.term] ++ p.argument.toArray do
    if term.trimAscii.isEmpty || term.utf8ByteSize > 32768 then
      throw "Each term must contain between 1 and 32768 UTF-8 bytes."

def decodeSession (raw : String) : Except String Session := do
  let session : Session ← fromJson? (← Json.parse raw)
  unless session.imports.all validModuleName do
    throw "Use module identifiers such as Mathlib.Data.Nat.Basic in imports."
  if session.cards.size > 100 then throw "The session can contain up to 100 cards."
  let mut ids : Std.HashSet String := {}
  for card in session.cards do
    if card.id.isEmpty || card.id == "focus" || ids.contains card.id then
      throw "Card IDs must be unique, nonempty strings. The ID `focus` is reserved."
    ids := ids.insert card.id
    validateProbe { term := card.term }
  if let some focus := session.focus then
    validateProbe focus
    if focus.mode == "evaluate" then throw "Use check, step, or reduce for a watched focus."
  return session

def commandFor (id : String) (probe : Probe) : String :=
  let argument := probe.argument.map (fun text => " " ++ reprStr text) |>.getD ""
  s!"#workbench_inspect {reprStr id} {reprStr probe.mode} {reprStr probe.term}{argument}\n"

def decodeOutput (output : IO.Process.Output) : Batch × Option String := Id.run do
  let mut batch : Batch := { exitCode := output.exitCode.toNat }
  let mut lesson := none
  for line in output.stdout.splitOn "\n" do
    if line.isEmpty then continue
    if let some metadata := line.dropPrefix? "LEAN_WORKBENCH_LESSON " then
      lesson := some metadata.toString
      continue
    let entry := (Json.parse line).toOption
    let message : String := entry.bind (fun value => (value.getObjValAs? String "data").toOption) |>.getD line
    if let some report := message.dropPrefix? "LEAN_WORKBENCH " then
      if let .ok result := Json.parse report.toString then
        batch := { batch with results := batch.results.push result }
        continue
    batch := { batch with diagnostics := batch.diagnostics.push <| entry.getD (Json.mkObj [
      ("severity", toJson "information"), ("data", toJson line)]) }
  if !output.stderr.trimAscii.isEmpty then
    batch := { batch with diagnostics := batch.diagnostics.push <| Json.mkObj [
      ("severity", toJson (if output.exitCode == 0 then "warning" else "error")),
      ("data", toJson output.stderr)] }
  if output.exitCode == 124 || output.exitCode == 137 then
    batch := { batch with diagnostics := batch.diagnostics.push <| Json.mkObj [
      ("severity", toJson "error"), ("data", toJson "Lean exceeded the workbench time limit.")] }
  return (batch, lesson)

def runLean (runner : Runner) (args : Array String) (input : String) : IO IO.Process.Output :=
  IO.Process.output {
    cmd := "timeout"
    args := #["--kill-after=2s", s!"{runner.timeout}s", runner.command] ++ runner.initialArgs ++ args
    cwd := some runner.cwd
  } (some input)

def runBatch (runner : Runner) (session : Session) (probes : Array (String × Probe)) : IO Batch := do
  let imports := String.join (session.imports.toList.map (fun name => s!"import {name}\n"))
  let commands := String.join (probes.toList.map (fun (id, probe) => commandFor id probe))
  let input := imports ++ runner.worker ++ "\n" ++ session.context ++ "\n" ++ commands
  return (decodeOutput (← runLean runner #["--stdin", "--json"] input)).1

def runLesson (runner : Runner) (path : FilePath) (source : String) (probe : Option Probe := none) : IO (Batch × Option String) := do
  let some worker := runner.lessonWorker | throw (IO.userError "The Lean lesson worker is unavailable.")
  let request := probe.map (fun probe => (toJson probe).compress) |>.getD ""
  let input := (Json.mkObj [("source", toJson source), ("request", toJson request)]).compress
  return decodeOutput (← runLean runner #["--json", "--run", worker.toString, path.toString] input)

def inspectSession (runner : Runner) (session : Session) : IO Batch := do
  let probes := session.cards.map fun card => (card.id, { term := card.term : Probe })
  let probes := match session.focus with
    | some focus => probes.push ("focus", focus)
    | none => probes
  runBatch runner session probes

inductive SessionRead where
  | contents (value : String)
  | error (message : String)
  deriving BEq

def readSession (path : FilePath) : IO SessionRead := do
  try
    let info ← path.metadata
    if info.byteSize > 262144 then
      return .error "The session file exceeds 256 KiB."
    return .contents (← IO.FS.readFile path)
  catch reason =>
    return .error reason.toString

def watch (path : FilePath) (runner : Runner) (ref : IO.Ref Snapshot) : IO Unit := do
  let mut previous : Option SessionRead := none
  let mut revision := 0
  repeat
    let reading ← readSession path
    if previous != some reading then
      previous := some reading
      revision := revision + 1
      ref.set { revision }
      let snapshot ← try
        match reading with
        | .error reason => pure { revision, status := "error", error := some reason }
        | .contents raw =>
          if path.extension == some "lean" then
            let (batch, metadata) ← runLesson runner path raw
            let decoded := match metadata with
              | some value => decodeSession value
              | none => .error "Lean could not load the lesson. See Lean diagnostics."
            match decoded with
            | .ok session => pure { revision, status := "ready", session := some session, batch }
            | .error reason => pure { revision, status := "error", error := some reason, batch }
          else
            let session ← IO.ofExcept (decodeSession raw)
            ref.set { revision, session := some session }
            let batch ← inspectSession runner session
            pure { revision, status := "ready", session := some session, batch }
      catch reason => pure { revision, status := "error", error := some reason.toString }
      if (← readSession path) == reading then
        ref.set snapshot
    IO.sleep 180

structure BoardServer where
  page : String
  script : String
  style : String
  port : UInt16
  path : FilePath
  runner : Runner
  snapshot : IO.Ref Snapshot

def jsonResponse (value : Json) (status : Status := .ok) : ContextAsync (Response Body.Any) :=
  Response.new |>.status status |>.header! "Cache-Control" "no-store" |>.json value.compress

def errorResponse (message : String) (status : Status := .badRequest) : ContextAsync (Response Body.Any) :=
  jsonResponse (Json.mkObj [("error", toJson message)]) status

def acceptedOrigin (self : BoardServer) (req : Request Body.Stream) : Bool :=
  let localHosts := #[s!"127.0.0.1:{self.port}", s!"localhost:{self.port}"]
  let host := (req.line.headers.get? (Header.Name.ofString! "host")).map toString
  let origin := (req.line.headers.get? (Header.Name.ofString! "origin")).map toString
  host.any localHosts.contains &&
    origin.all (fun origin => localHosts.any (fun host => origin == "http://" ++ host))

def analyze (self : BoardServer) (req : Request Body.Stream) : ContextAsync (Response Body.Any) := do
  let contentType := (req.line.headers.get? (Header.Name.ofString! "content-type")).map toString
  unless contentType.any (·.startsWith "application/json") do
    return ← errorResponse "Send the request as application/json."
  let body : String ← req.body.readAll (maximumSize := some 131072)
  let decoded : Except String RequestProbe := do
    let request ← fromJson? (← Json.parse body)
    validateProbe request.toProbe
    pure request
  let .ok request := decoded |
    return ← errorResponse (match decoded with | .error reason => reason | _ => "Invalid request.")
  let snapshot ← self.snapshot.get
  unless snapshot.revision == request.revision do
    return ← errorResponse "The session changed. Try again with the new revision." .conflict
  let some session := snapshot.session | return ← errorResponse "The session file needs a valid context."
  try
    let task ← IO.asTask (if self.path.extension == some "lean" then
      Prod.fst <$> runLesson self.runner self.path session.context (some request.toProbe)
    else
      runBatch self.runner session #[("probe", request.toProbe)]) .dedicated
    let batch ← Async.ofAsyncTask task
    unless (← self.snapshot.get).revision == request.revision do
      return ← errorResponse "The session changed while Lean was checking." .conflict
    return ← jsonResponse (toJson batch)
  catch reason =>
    errorResponse reason.toString .internalServerError

instance : Server.Handler BoardServer where
  onRequest self req := do
    unless acceptedOrigin self req do return ← errorResponse "Use the local workbench address." .forbidden
    match req.line.method, toString req.line.uri with
    | .get, "/" => Response.ok |>.header! "Cache-Control" "no-store" |>.html self.page
    | .get, "/app.js" =>
      Response.ok |>.header! "Cache-Control" "no-store" |>.header! "Content-Type" "text/javascript; charset=utf-8" |>.fromBytes self.script.toUTF8
    | .get, "/style.css" =>
      Response.ok |>.header! "Cache-Control" "no-store" |>.header! "Content-Type" "text/css; charset=utf-8" |>.fromBytes self.style.toUTF8
    | .get, "/api/session" =>
      let snapshot ← self.snapshot.get
      jsonResponse (Json.mkObj [("snapshot", toJson snapshot), ("path", toJson self.path.toString)])
    | .post, "/api/check" => analyze self req
    | _, _ => errorResponse "Unknown workbench route." .notFound

def parseArgs (args : List String) (settings : Settings := {}) : Except String Settings := do
  match args with
  | [] =>
    if settings.session.toString.isEmpty then throw "Pass --session PATH to select the watched file."
    return settings
  | "--session" :: path :: rest => parseArgs rest { settings with session := path }
  | "--project" :: path :: rest => parseArgs rest { settings with project := path }
  | "--port" :: value :: rest =>
    let some port := value.toNat? | throw "The port must be an integer."
    unless port > 0 && port < 65536 do throw "The port must be between 1 and 65535."
    parseArgs rest { settings with port := port.toUInt16 }
  | "--timeout" :: value :: rest =>
    let some timeout := value.toNat? | throw "The timeout must be an integer."
    unless timeout > 0 do throw "The timeout must be positive."
    parseArgs rest { settings with timeout }
  | flag :: _ => throw s!"Unknown or incomplete option: {flag}"

def usage : String := "lean-type-workbench --session PATH [--project DIR] [--port 7410] [--timeout 20]\n" ++
  "lean-type-workbench --init PATH"

def ancestorHasToolchain (start : FilePath) : IO Bool := do
  let mut dir := start
  repeat
    if ← (dir / "lean-toolchain").pathExists then return true
    let some parent := dir.parent | return false
    if parent == dir then return false
    dir := parent

def serve (settings : Settings) (assets session : FilePath) (runner : Runner) : IO Unit := do
  let snapshot ← IO.mkRef ({} : Snapshot)
  let handler : BoardServer := {
    page := ← IO.FS.readFile (assets / "index.html")
    script := ← IO.FS.readFile (assets / "app.js")
    style := ← IO.FS.readFile (assets / "style.css")
    port := settings.port, path := session, runner, snapshot
  }
  Async.block do
    let addr : Std.Net.SocketAddress := .v4 ⟨.ofParts 127 0 0 1, settings.port⟩
    let server ← Server.serve addr handler { maxConnections := 24 }
    let _watcher ← IO.asTask (watch session runner snapshot) .dedicated
    IO.println s!"Lean Type Workbench at http://127.0.0.1:{settings.port}/"
    IO.println s!"Watching {session}"
    (← IO.getStdout).flush
    server.waitShutdown

def start (settings : Settings) : IO Unit := do
  let assets : FilePath := (← IO.getEnv "LEAN_WORKBENCH_ASSETS").getD "."
  let cwd ← IO.FS.realPath settings.project
  let current ← IO.currentDir
  let session := if settings.session.isAbsolute then settings.session else current / settings.session
  let useLake ← (cwd / "lakefile.lean").pathExists <||> (cwd / "lakefile.toml").pathExists
  let bundledBin := (← IO.getEnv "LEAN_WORKBENCH_BIN").map FilePath.mk
  let executable := if useLake then "lake" else "lean"
  let command ← if ← ancestorHasToolchain cwd then pure executable else
    pure (bundledBin.map (fun dir => (dir / executable).toString) |>.getD executable)
  let runner : Runner := {
    worker := ← IO.FS.readFile (assets / "Worker.lean")
    lessonWorker := none
    cwd, command, timeout := settings.timeout
    initialArgs := if useLake then #["env", "lean"] else #[]
  }
  if session.extension == some "lean" then
    IO.FS.withTempDir fun dir => do
      let path := dir / "Worker.lean"
      IO.FS.writeFile path (runner.worker ++ "\n" ++ (← IO.FS.readFile (assets / "Lesson.lean")))
      serve settings assets session { runner with lessonWorker := some path }
  else
    serve settings assets session runner

end TypeWorkbench

def main (args : List String) : IO Unit := do
  match args with
  | [] | ["--help"] => IO.println TypeWorkbench.usage
  | ["--init", path] =>
    let content ← if (System.FilePath.mk path).extension == some "lean" then do
      let assets : System.FilePath := (← IO.getEnv "LEAN_WORKBENCH_ASSETS").getD "."
      IO.FS.readFile (assets / "Example.lean")
    else pure ((toJson TypeWorkbench.exampleSession).pretty ++ "\n")
    let handle ← IO.FS.Handle.mk path .writeNew
    handle.putStr content
  | rest =>
    let settings ← IO.ofExcept (TypeWorkbench.parseArgs rest)
    TypeWorkbench.start settings
