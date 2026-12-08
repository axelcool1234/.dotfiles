"use strict";

const ui = Object.fromEntries([
  "title", "connection", "session-error", "board", "viewport", "stage", "links", "board-hint", "add-term",
  "checking", "empty-inspector", "selection", "selection-title", "selection-source", "apply", "swap",
  "step", "reduce", "evaluate", "edit", "remove", "probe-error", "result", "result-type", "result-term",
  "application", "argument-type", "expected-type", "inference-view", "assignments", "evaluation",
  "evaluation-title", "evaluation-output", "keep-reduction", "subterm-hint", "subterm-selection",
  "subterm-source", "subterm-type", "subterm-parent", "keep-subterm", "context", "session-path", "diagnostic-details",
  "diagnostics", "term-dialog", "new-term", "term-source", "cancel-term",
].map(id => [id, document.getElementById(id)]));

const motionPreference = matchMedia("(prefers-reduced-motion: reduce)");
const instruction = "Move terms around. Drop an argument onto a function to apply it.";
const nodes = new Map();
const margin = 14;
const gap = 15;
let serial = 0;
let selected;
let attempt;
let choosing = false;
let running;
let drag;
let suppressClick;
let sessionKey;
let currentSession;
let focusSignature;
let ready = false;
let revision;
let issue;
let reductionView;
let reductionRanges = [];
let reductionText = [];
let subterm;

function message(element, value) {
  element.textContent = value ?? "";
  element.hidden = !value;
}

function compact(source) {
  return source.replace(/\s+/g, " ");
}

function sourceFor({term, argument}) {
  return argument ? `(\n${term}\n) (\n${argument}\n)` : term;
}

function shortSource(source) {
  const text = compact(source);
  return text.length > 42 ? `${text.slice(0, 39)}…` : text;
}

function setHint(value) {
  ui["board-hint"].textContent = value ?? (choosing
    ? `Choose an argument for ${shortSource(selected.term)}. Escape cancels.`
    : instruction);
}

function placeNode(node, x, y) {
  const right = Math.max(margin, ui.stage.clientWidth - node.element.offsetWidth - margin);
  node.x = Math.round(Math.min(Math.max(x, margin), right));
  node.y = Math.round(Math.max(y, margin));
  node.element.style.left = `${node.x}px`;
  node.element.style.top = `${node.y}px`;
}

function openPosition(node, preferred) {
  const width = node.element.offsetWidth;
  const height = node.element.offsetHeight;
  const right = Math.max(margin, ui.stage.clientWidth - width - margin);
  const fits = (x, y) => [...nodes.values()].every(other => other === node ||
    other.x == null || x + width + gap / 2 < other.x || other.x + other.element.offsetWidth + gap / 2 < x ||
    y + height + gap / 2 < other.y || other.y + other.element.offsetHeight + gap / 2 < y);
  if (preferred) {
    const x = Math.max(margin, Math.min(right, preferred.x));
    if (fits(x, preferred.y)) return {x, y: preferred.y};
  }
  for (let y = margin; ; y += height + gap) {
    for (let x = margin; x <= right; x += width + gap) {
      if (fits(x, y)) return {x, y};
    }
  }
}

function updateBoard() {
  const lines = [];
  let bottom = 0;
  for (const node of nodes.values()) {
    bottom = Math.max(bottom, node.y + node.element.offsetHeight);
    for (const parent of node.inputs ?? []) {
      if (nodes.get(parent.id) !== parent) continue;
      const x = parent.x + parent.element.offsetWidth / 2;
      const y = parent.y + parent.element.offsetHeight / 2;
      const dx = node.x + node.element.offsetWidth / 2 - x;
      const dy = node.y + node.element.offsetHeight / 2 - y;
      const line = document.createElement("span");
      line.className = node === selected ? "link active" : "link";
      Object.assign(line.style, {left: `${x}px`, top: `${y}px`, width: `${Math.hypot(dx, dy)}px`, transform: `rotate(${Math.atan2(dy, dx)}rad)`});
      lines.push(line);
    }
  }
  ui.stage.style.height = `${bottom + 2 * margin}px`;
  ui.links.replaceChildren(...lines);
}

function paintNode(node) {
  const report = node.report;
  const expression = compact(node.term);
  node.expression.textContent = node.inputs && report?.term ? compact(report.term) : expression;
  node.type.textContent = report?.type?.text ?? (report?.ok === false ? "Lean error" : "Type pending");
  node.type.classList.toggle("error", report?.ok === false);
  const stale = node.stale && report ? "Select to recheck in the updated lesson" : undefined;
  node.element.dataset.stale = String(Boolean(stale));
  node.element.title = [node.label, node.term, report?.type?.text ?? report?.error, stale].filter(Boolean).join("\n");
  node.element.setAttribute("aria-label", [node.label ?? expression, node.type.textContent, stale].filter(Boolean).join(", "));
  node.element.setAttribute("aria-pressed", String(node === selected));
}

function addNode(data, preferred) {
  const element = document.createElement("button");
  const expression = document.createElement("code");
  const type = document.createElement("code");
  element.type = "button";
  element.className = `term-node${data.inputs ? " derived" : ""}`;
  element.dataset.node = data.id;
  expression.className = "expression";
  type.className = "node-type";
  element.append(expression, type);
  ui.stage.append(element);
  const node = {...data, element, expression, type};
  nodes.set(node.id, node);
  paintNode(node);
  const {x, y} = openPosition(node, preferred);
  placeNode(node, x, y);
  const activate = () => {
    if (choosing && selected) combine(selected, node);
    else selectNode(node);
  };
  element.addEventListener("click", event => {
    if (!event.detail || suppressClick !== node.id) activate();
  });
  element.addEventListener("keydown", event => {
    if (event.key !== "Enter" && event.key !== " ") return;
    event.preventDefault();
    if (!event.repeat) activate();
  });
  element.addEventListener("pointerdown", event => startMove(event, node));
  return node;
}

function revealNode(node) {
  const viewport = ui.viewport;
  if (node.y < viewport.scrollTop || node.y + node.element.offsetHeight > viewport.scrollTop + viewport.clientHeight) {
    viewport.scrollTop = node.y - margin;
  }
}

function setDropTarget(current, target) {
  if (current.target === target) return;
  current.target?.element.classList.remove("drop-target");
  current.label?.remove();
  current.target = target;
  if (target) {
    const label = document.createElement("span");
    label.className = "drop-label";
    label.textContent = "Apply here";
    target.element.append(label);
    target.element.classList.add("drop-target");
    current.label = label;
    setHint(`Apply ${shortSource(target.term)} to ${shortSource(current.node.term)}.`);
  } else {
    setHint();
  }
}

function startMove(event, node) {
  if (!event.isPrimary || event.button !== 0 || drag) return;
  suppressClick = null;
  const current = {
    node, startX: event.clientX, startY: event.clientY,
    x: node.x, y: node.y, scroll: ui.viewport.scrollTop,
  };
  drag = current;
  node.element.setPointerCapture(event.pointerId);
  const move = event => {
    const dx = event.clientX - current.startX;
    const dy = event.clientY - current.startY;
    if (!current.moving && Math.hypot(dx, dy) < 5) return;
    current.moving = true;
    node.element.classList.add("dragging");
    const bounds = ui.viewport.getBoundingClientRect();
    if (event.clientY > bounds.bottom - 24) ui.viewport.scrollTop += 14;
    if (event.clientY < bounds.top + 24) ui.viewport.scrollTop -= 14;
    const y = current.y + dy + ui.viewport.scrollTop - current.scroll;
    placeNode(node, current.x + dx, Math.min(y, ui.viewport.scrollTop + ui.viewport.clientHeight - 22));
    const candidate = document.elementsFromPoint(event.clientX, event.clientY)
      .map(element => element.closest("[data-node]"))
      .find(element => element && element !== node.element);
    setDropTarget(current, ready ? nodes.get(candidate?.dataset.node) : undefined);
    updateBoard();
  };
  const finish = event => {
    if (drag !== current) return;
    drag = null;
    node.element.removeEventListener("pointermove", move);
    node.element.removeEventListener("pointerup", finish);
    node.element.removeEventListener("lostpointercapture", finish);
    if (!current.moving) return;
    suppressClick = node.id;
    node.element.classList.remove("dragging");
    const target = current.target;
    setDropTarget(current, undefined);
    if (event.type !== "pointerup" || target) placeNode(node, current.x, current.y);
    updateBoard();
    if (event.type === "pointerup" && target && nodes.has(target.id)) combine(target, node);
  };
  node.element.addEventListener("pointermove", move);
  node.element.addEventListener("pointerup", finish);
  node.element.addEventListener("lostpointercapture", finish);
}

function diagnosticText(diagnostics = [], level) {
  return diagnostics.filter(d => !level || d.severity === level).map(d => d.data?.trimEnd()).filter(Boolean).join("\n\n");
}

function renderType(frame, view) {
  const plain = `${view.domain} → ${view.codomain}`;
  const parens = `(${view.domain}) → ${view.codomain}`;
  if (!view.domain || !view.codomain || view.binder || (view.text !== plain && view.text !== parens)) {
    frame.textContent = view.text;
    return [];
  }
  const parts = ["domain", "codomain"].map(role => {
    const element = document.createElement("span");
    element.className = "type-part";
    element.dataset.role = role;
    element.textContent = role === "domain" && view.text === parens ? `(${view[role]})` : view[role];
    return {text: view[role], element};
  });
  frame.replaceChildren(parts[0].element, document.createTextNode("→"), parts[1].element);
  return parts;
}

function moveType(source, target) {
  const start = source.getBoundingClientRect();
  const end = target.getBoundingClientRect();
  const guide = source.cloneNode(true);
  guide.classList.add("motion-token");
  guide.setAttribute("aria-hidden", "true");
  Object.assign(guide.style, {left: `${start.left}px`, top: `${start.top}px`, width: `${start.width}px`});
  document.body.append(guide);
  const transform = `translate(${end.left - start.left}px, ${end.top - start.top}px)`;
  const animation = guide.animate([{opacity: 1}, {transform, opacity: 0}], {duration: 470, easing: "ease-out"});
  animation.finished.then(() => guide.remove(), () => guide.remove());
}

function renderApplication(view, animated) {
  ui.application.hidden = !view;
  if (!view) return;
  const parts = renderType(ui["argument-type"], view.input);
  ui["expected-type"].textContent = view.functionType.domain ?? view.functionType.text;
  const bindings = view.assignments.map(({parameter, value}) => {
    const binding = document.createElement("code");
    binding.className = "binding";
    binding.textContent = `${parameter} := ${value}`;
    const matches = parts.filter(part => part.text === value);
    if (matches.length === 1) binding.dataset.role = matches[0].element.dataset.role;
    return [binding, matches.length === 1 ? matches[0].element : undefined];
  });
  ui["inference-view"].hidden = !bindings.length;
  ui.assignments.replaceChildren(...bindings.map(([binding]) => binding));
  if (animated && !motionPreference.matches) {
    for (const [binding, part] of bindings) if (part) moveType(part, binding);
  }
}

function enclosingTerm(range) {
  return reductionRanges.find(candidate => candidate !== range && candidate.start <= range.start && candidate.stop >= range.stop);
}

function showSubterm(range) {
  subterm = range;
  ui["subterm-selection"].hidden = !range;
  if (!range) return;
  ui["subterm-source"].textContent = reductionText.slice(range.start, range.stop).join("");
  ui["subterm-type"].textContent = range.type;
  ui["subterm-parent"].disabled = !enclosingTerm(range);
  ui["keep-subterm"].disabled = !range.reusable || !ready;
  for (const element of ui["evaluation-output"].querySelectorAll(".subterm")) {
    const {start, stop} = element.dataset;
    element.classList.toggle("selected", range.start <= Number(start) && range.stop >= Number(stop));
  }
}

function renderReduction(view, output) {
  ui["subterm-hint"].hidden = !view?.subterms?.length;
  if (!view?.subterms?.length) {
    reductionView = undefined;
    reductionRanges = [];
    reductionText = [];
    showSubterm(undefined);
    ui["evaluation-output"].textContent = output;
    return;
  }
  if (reductionView === view) return;
  reductionView = view;
  reductionText = Array.from(view.text);
  const distinct = new Map(view.subterms.map(range => [`${range.start}:${range.stop}`, range]));
  reductionRanges = [...distinct.values()].sort((a, b) => (a.stop - a.start) - (b.stop - b.start));
  const boundaries = Array.from(new Set([0, reductionText.length, ...reductionRanges.flatMap(({start, stop}) => [start, stop])]))
    .sort((a, b) => a - b);
  const segments = [];
  for (let i = 1; i < boundaries.length; i++) {
    const start = boundaries[i - 1];
    const stop = boundaries[i];
    const text = reductionText.slice(start, stop).join("");
    const range = reductionRanges.find(range => range.start <= start && range.stop >= stop);
    if (!range || !text.trim()) {
      segments.push(document.createTextNode(text));
      continue;
    }
    const element = document.createElement("span");
    element.className = "subterm";
    element.dataset.start = start;
    element.dataset.stop = stop;
    element.textContent = text;
    element.title = range.type;
    element.tabIndex = 0;
    element.setAttribute("role", "button");
    element.addEventListener("click", () => showSubterm(range));
    element.addEventListener("keydown", event => {
      if (event.key !== "Enter" && event.key !== " ") return;
      event.preventDefault();
      showSubterm(range);
    });
    segments.push(element);
  }
  ui["evaluation-output"].replaceChildren(...segments);
  showSubterm(undefined);
}

function ascribe(term, type) {
  return `(\n${term}\n : ${type})`;
}

function renderInspector(animated = false) {
  const node = selected;
  const report = node?.stale ? undefined : node?.report;
  const inputs = attempt?.inputs ?? node?.inputs;
  const source = attempt ? sourceFor(attempt.probe) : node?.term;
  ui["empty-inspector"].hidden = Boolean(source);
  ui.selection.hidden = !source;
  ui["add-term"].disabled = !ready;
  ui["selection-title"].textContent = node?.label ?? (inputs ? "Application" : "Term");
  ui["selection-source"].textContent = source ?? "";
  ui.apply.textContent = choosing ? "Cancel apply" : "Apply…";
  ui.apply.setAttribute("aria-pressed", String(choosing));
  ui.apply.disabled = !ready || !node;
  ui.swap.hidden = inputs?.length !== 2 || !inputs.every(input => nodes.get(input.id) === input);
  ui.swap.disabled = !ready;
  ui.step.disabled = !ready || !node;
  ui.reduce.disabled = !ready || !node;
  ui.evaluate.disabled = !ready || !node;
  ui.edit.disabled = !ready || !source;
  ui.remove.hidden = node?.kind !== "experiment";
  for (const term of nodes.values()) term.element.setAttribute("aria-pressed", String(term === node));
  ui.board.dataset.choosing = String(choosing);
  const evaluationError = report && node.mode === "evaluate" ? diagnosticText(node.diagnostics, "error") : "";
  const error = issue ?? (report?.ok === false ? report.error ?? "Lean could not check this term." : evaluationError);
  message(ui["probe-error"], error);
  ui.result.hidden = !report?.type;
  if (report?.type) {
    renderType(ui["result-type"], report.type);
    message(ui["result-term"], compact(node.term) === report.term ? "" : report.term);
  }
  renderApplication(report?.application, animated);
  const normal = report?.reduced;
  const evaluated = report?.ok && node.mode === "evaluate"
    ? diagnosticText(node.diagnostics, "information") || (!error ? "Completed." : undefined)
    : undefined;
  ui.evaluation.hidden = normal == null && !evaluated;
  const stepping = node?.mode === "step";
  ui["evaluation-title"].textContent = normal == null ? "Evaluation output" : stepping
    ? (report.reduction?.changed ? "One reduction step" : "No head reduction here") : "Normal form";
  renderReduction(report?.reduction, normal ?? evaluated ?? "");
  ui["keep-reduction"].textContent = stepping ? "Add this step" : "Add normal form";
  ui["keep-reduction"].hidden = normal == null || (stepping && !report.reduction?.changed);
  ui["keep-reduction"].disabled = !ready;
  setHint();
  updateBoard();
}

function cancelRequest() {
  running?.abort();
  running = undefined;
  ui.checking.textContent = "";
}

async function check(probe, mode, receive) {
  cancelRequest();
  if (!ready) return;
  const request = new AbortController();
  const requestRevision = revision;
  running = request;
  ui.checking.textContent = {check: "Checking…", step: "Reducing…", reduce: "Reducing…", evaluate: "Evaluating…"}[mode];
  try {
    const response = await fetch("/api/check", {
      method: "POST",
      headers: {"Content-Type": "application/json"},
      body: JSON.stringify({...probe, revision: requestRevision, mode}),
      signal: request.signal,
    });
    const batch = await response.json();
    if (request !== running || requestRevision !== revision) return;
    if (!response.ok) throw new Error(batch.error ?? `HTTP ${response.status}`);
    const report = batch.results.find(result => result.id === "probe");
    const error = diagnosticText(batch.diagnostics, "error");
    if (!report?.ok) {
      issue = report?.error ?? (error || "Lean returned no type for this term.");
    } else if (mode === "evaluate" && error) {
      issue = error;
    }
    receive(report, batch.diagnostics);
  } catch (error) {
    if (request !== running || error.name === "AbortError") return;
    issue = error.message;
    renderInspector();
  } finally {
    if (request === running) cancelRequest();
  }
}

function inspectNode(node, mode) {
  issue = undefined;
  choosing = false;
  renderInspector();
  check(node.probe ?? {term: node.term}, mode, (report, diagnostics) => {
    node.report = report ?? {ok: false, error: issue};
    node.stale = false;
    node.mode = mode;
    node.diagnostics = diagnostics;
    paintNode(node);
    renderInspector(true);
  });
}

function selectNode(node) {
  cancelRequest();
  selected = node;
  attempt = undefined;
  choosing = false;
  issue = undefined;
  renderInspector();
  if (node && (!node.report || node.stale)) inspectNode(node, "check");
}

function combine(fn, arg) {
  if (!ready) return;
  const probe = {term: fn.term, argument: arg.term};
  const inputs = [fn, arg];
  selected = undefined;
  attempt = {probe, inputs};
  choosing = false;
  issue = undefined;
  renderInspector();
  setHint(`Checking ${shortSource(fn.term)} applied to ${shortSource(arg.term)}.`);
  check(probe, "check", report => {
    if (report?.ok) {
      const position = {x: (fn.x + arg.x) / 2, y: Math.max(fn.y, arg.y) + fn.element.offsetHeight + gap};
      const node = addNode({id: `term-${++serial}`, term: sourceFor(probe), kind: "experiment", probe, inputs, report}, position);
      selected = node;
      attempt = undefined;
      renderInspector(true);
      revealNode(node);
      node.element.focus({preventScroll: true});
      setHint(`Added ${shortSource(report.term)}. You can use it in another application.`);
      if (!motionPreference.matches) node.element.animate(
        [{opacity: .28, transform: "translateY(-12px) scale(.96)"}, {opacity: 1, transform: "none"}],
        {duration: 360, easing: "ease-out"},
      );
    } else {
      renderInspector();
      setHint("Lean rejected the application. See the inspector for the error.");
    }
  });
}

function addExperiment(source, input) {
  const from = selected;
  const preferred = from ? {x: from.x, y: from.y + from.element.offsetHeight + gap} : undefined;
  const node = addNode({id: `term-${++serial}`, term: source, kind: "experiment", inputs: input ? [input] : undefined}, preferred);
  selectNode(node);
  revealNode(node);
  node.element.focus({preventScroll: true});
}

function removeNode(node) {
  nodes.delete(node.id);
  node.element.remove();
  if (node === selected) selectNode(undefined);
}

function syncSeeds(session, results) {
  const reports = new Map(results.map(report => [report.id, report]));
  const seeds = new Map(session.cards.map(card => [`lesson-${card.id}`, {...card, report: reports.get(card.id)}]));
  if (session.focus) {
    const report = reports.get("focus");
    seeds.set("lesson-focus", {label: "Lesson focus", term: report?.source ?? sourceFor(session.focus), report,
      mode: session.focus.mode});
  }
  for (const node of nodes.values()) {
    if (node.kind === "lesson" && !seeds.has(node.id)) removeNode(node);
    else if (node.kind === "experiment") {
      node.stale = true;
      paintNode(node);
    }
  }
  for (const [id, data] of seeds) {
    const node = nodes.get(id);
    if (node && node.term === data.term) {
      Object.assign(node, {...data, id, stale: false});
      paintNode(node);
    } else {
      const position = node ? {x: node.x, y: node.y} : undefined;
      const wasSelected = node && node === selected;
      if (node) removeNode(node);
      const replacement = addNode({...data, id, kind: "lesson"}, position);
      if (wasSelected) selected = replacement;
    }
  }
}

function refreshSession(snapshot, path) {
  const key = JSON.stringify([path, snapshot.revision, snapshot.status, snapshot.session]);
  if (key === sessionKey) return;
  sessionKey = key;
  const session = snapshot.session;
  const previouslyReady = ready;
  ready = snapshot.status === "ready" && Boolean(session);
  revision = snapshot.revision;
  cancelRequest();
  attempt = undefined;
  choosing = false;
  issue = undefined;
  ui["session-path"].textContent = path;
  message(ui["session-error"], snapshot.error);
  const diagnostics = diagnosticText(snapshot.batch.diagnostics);
  ui["diagnostic-details"].hidden = !diagnostics;
  ui.diagnostics.textContent = diagnostics;
  if (ready) {
    currentSession = session;
    const signature = JSON.stringify(session.focus);
    syncSeeds(session, snapshot.batch.results);
    if (signature !== focusSignature && session.focus) selected = nodes.get("lesson-focus");
    focusSignature = signature;
  } else if (previouslyReady) {
    for (const node of nodes.values()) {
      node.stale = true;
      paintNode(node);
    }
  }
  ui.title.textContent = currentSession?.title || "Term workspace";
  ui.context.textContent = (currentSession?.imports ?? []).map(name => `import ${name}`)
    .concat(currentSession?.context ?? "").join("\n");
  renderInspector();
  if (ready && selected && (!selected.report || selected.stale)) inspectNode(selected, "check");
}

async function poll() {
  try {
    const response = await fetch("/api/session", {cache: "no-store"});
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    const {snapshot, path} = await response.json();
    refreshSession(snapshot, path);
    ui.connection.textContent = snapshot.status === "checking" ? "Checking lesson…" :
      snapshot.status === "error" ? "Lesson needs attention" : "Watching lesson file";
    ui.connection.dataset.ready = String(ready);
  } catch (error) {
    ui.connection.textContent = `Connection lost (${error.message})`;
    ui.connection.dataset.ready = "false";
  } finally {
    setTimeout(poll, 500);
  }
}

function openEditor(source = "") {
  ui["term-source"].value = source;
  ui["term-dialog"].showModal();
}

ui["add-term"].addEventListener("click", () => openEditor());
ui.edit.addEventListener("click", () => openEditor(selected?.term ?? sourceFor(attempt.probe)));
ui["cancel-term"].addEventListener("click", () => ui["term-dialog"].close());
ui["new-term"].addEventListener("submit", event => {
  event.preventDefault();
  const source = ui["term-source"].value.trim();
  if (!source || !ready) return;
  ui["term-dialog"].close();
  addExperiment(source);
});
ui["term-source"].addEventListener("keydown", event => {
  if (event.key === "Enter" && (event.ctrlKey || event.metaKey)) ui["new-term"].requestSubmit();
});
ui.apply.addEventListener("click", () => {
  choosing = !choosing;
  renderInspector();
  if (choosing) (selected.element.nextElementSibling ?? ui.stage.querySelector(".term-node"))?.focus();
});
ui.swap.addEventListener("click", () => {
  const [fn, arg] = attempt?.inputs ?? selected.inputs;
  combine(arg, fn);
});
ui.step.addEventListener("click", () => inspectNode(selected, "step"));
ui.reduce.addEventListener("click", () => inspectNode(selected, "reduce"));
ui.evaluate.addEventListener("click", () => inspectNode(selected, "evaluate"));
ui["keep-reduction"].addEventListener("click", () => addExperiment(ascribe(selected.report.reduced, selected.report.type.text), selected));
ui["subterm-parent"].addEventListener("click", () => showSubterm(enclosingTerm(subterm)));
ui["keep-subterm"].addEventListener("click", () => addExperiment(ascribe(ui["subterm-source"].textContent, subterm.type), selected));
ui.remove.addEventListener("click", () => { removeNode(selected); ui["add-term"].focus(); });
document.addEventListener("keydown", event => {
  if (event.key === "Escape" && choosing && !ui["term-dialog"].open) {
    choosing = false;
    renderInspector();
    selected.element.focus();
  }
});
let previousWidth;
new ResizeObserver(() => {
  const width = ui.stage.clientWidth;
  if (width === previousWidth) return;
  if (previousWidth && !drag) {
    const positions = [...nodes.values()].map(node => [node, {x: node.x * width / previousWidth, y: node.y}]);
    const reflow = width < previousWidth - gap;
    if (reflow) for (const [node] of positions) node.x = undefined;
    for (const [node, preferred] of positions) {
      const {x, y} = reflow ? openPosition(node, preferred) : preferred;
      placeNode(node, x, y);
    }
  }
  previousWidth = width;
  updateBoard();
}).observe(ui.stage);
poll();
