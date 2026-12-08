# Lean Type Workbench

From a Lean project, create a lesson file and start the server.

```sh
nix run ~/.dotfiles#lean-type-workbench -- --init Workbench.lean
nix run ~/.dotfiles#lean-type-workbench -- --session Workbench.lean --project "$PWD"
```

Open `http://127.0.0.1:7410/`. Move terms around the workspace and drop an argument onto a function. You can also select the function, click **Apply…**, then select the argument. Lean checks the application, and a successful result appears as a new term connected to both inputs. Select it to inspect inferred arguments or use it in another application. **Swap inputs** reverses the order of an application.

**Add term** accepts any Lean term in the lesson scope. Select a term and use **Step** for a head reduction or **Reduce** for its normal form. Select a piece of the printed result to see the type Lean inferred in context. **Select enclosing term** expands the selection, and **Add subterm** puts a reusable piece on the workspace so you can reduce it on its own. You can also add the whole step or normal form. **Evaluate** runs Lean's `#eval` locally, including any I/O in the term. Use lesson files and projects you trust.

The server watches the file until you stop it. The browser follows saves automatically, including edits made by an assistant. A changed focus selects the new example. Terms added in the browser stay available while the tab is open, including across saves to the lesson file.

## Lean lessons

Write ordinary Lean imports, definitions, examples, and proofs. A marker comment immediately above a `#check` puts that term on the board. The file works with `lake env lean` and your editor's Lean integration.

```lean
-- workbench: title "Functor application"

section
universe u v
variable {F : Type u → Type v} [Functor F] {β : Type u}

-- workbench: card "Functor.map"
#check @Functor.map F _

-- workbench: card "List.cons"
#check @List.cons β

-- workbench: focus
#check (@Functor.map F _) (@List.cons β)
end
```

- The title is optional and goes on the first line. Use double-quoted strings for titles and card labels.
- Place the cards and focus where their terms share a scope. The board uses the Lean state just before the focus, or before the last card when there is no focus. Browser experiments can use the variables, namespaces, notation, and definitions available there.
- `focus` checks and selects the term. For an application with a final positional argument, the inspector shows how Lean matched it to the function. `focus step` shows a head reduction and `focus reduce` displays its normal form.
- The watcher checks the entire Lean file. Browser experiments replay commands up to the board's scope. Commands such as `#eval` in that prefix can run each time. Use files and projects you trust.

## JSON sessions

Existing JSON sessions also work. The extension selects the format. Pass a `.json` path to `--init` for a JSON starter.

```json
{
  "title": "Dependent application",
  "imports": [],
  "context": "",
  "cards": [
    {"id": "identity", "label": "Identity on Fin n", "term": "fun (n : Nat) (i : Fin n) => i"},
    {"id": "three", "label": "3", "term": "(3 : Nat)"}
  ],
  "focus": {"term": "fun (n : Nat) (i : Fin n) => i", "argument": "3", "mode": "check"}
}
```

- `imports` lists module names such as `Mathlib.Data.Nat.Basic`. `context` accepts Lean commands such as `open`, `variable`, and local definitions.
- `cards` uses unique string IDs. `focus` holds a term, an optional argument, and an optional mode (`check` or `reduce`). Omit `focus` or set it to `null` for an empty board on launch.

## Project and API

`--project` selects the project root. Lake projects run checks with `lake env lean` and use that project's toolchain. Supply `--port` for another loopback port or `--timeout` for a longer analysis limit, in seconds.

Tools can read `GET /api/session` for the current snapshot and submit `POST /api/check` with `Content-Type: application/json` and fields `revision`, `term`, optional `argument`, and optional `mode`. Set `revision` to the snapshot's revision. A stale request returns HTTP 409. Results include Lean diagnostics and inferred arguments when an application can be inspected.
