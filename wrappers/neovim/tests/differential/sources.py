"""Seeded standalone source fixtures, with nested pairs and misleading delimiters."""

import re


SOURCES = {
    "c": ("fixture.c", """\
int pick(int value) {{
  int values[] = {{ {first}, {second} }};
  const char *label = "café ] (";
  char close = ']';
  /* Unpaired in code: }} [ */
  return values[(value + {first}) % 2] + (label[0] == close);
}}

int main(void) {{
  return pick((({second})));
}}
"""),
    "lua": ("fixture.lua", """\
local function pick(value)
  local values = {{ {first}, {{ {second}, value }} }}
  local label = "café ] ("
  local close = ']'
  -- Misleading delimiters: }} [
  local long = [=[ another ) }} [ ]=]
  return (values[2])[1] + #label + #close + #long
end

return pick((({second})))
"""),
    "typescript": ("fixture.ts", """\
type Box<T> = {{ value: T }};

function pick(value: number): Box<number> {{
  const values = [{first}, [{second}, value]] as const;
  const label = `café ] (${{values[1][0]}})`;
  const close = ']';
  // Misleading delimiters: }} [
  return {{ value: (values[1][0] + label.length + close.length) }};
}}

export const result = pick((({second})));
"""),
    "typst": ("fixture.typ", """\
Motion replay fixture.

#let title = "café ] ("
#let close = "']'"
#let values = ({first}, ({second}, {first}))

= #title
// Decoy delimiters: }} ] (
Inline math $ (a + b) / c $ and display math:
$ sum_(i=1)^n (i + {first}) $

#for value in values [
  #repr(value)
]
"""),
    "lean": ("Fixture.lean", """\
def pick (value : Nat) : Nat :=
  let values := [{first}, {second}, (value + {first})]
  let label := "café ] ("
  let close := ']'
  -- Unpaired in code: }} [
  values[0]! + label.length + close.toNat

def witness (value : Nat) : Nat × Nat :=
  ⟨pick (value + {second}), {first}⟩

example : {first} + {second} = {first} + {second} := by rfl
"""),
    "cpp": ("fixture.cpp", """\
template <typename T, int N>
struct Box {{
  T values[N];
}};

int pick(int index) {{
  const Box<int, 2> boxed{{{{{first}, {second}}}}};
  const char *label = "café ] (";
  const char *raw = R"tag( ] }} " [ )tag";
  // Brackets inside comments: [ }}
  return boxed.values[(index + {first}) % 2] + (label[0] == raw[0]);
}}
"""),
    "python": ("fixture.py", '''\
def pick(index: int) -> tuple[int, str]:
    values = [{first}, ({second}, index)]
    label = f"café ] ({{values[1][0]}})"
    notes = """Literal text with a stray [ and }}."""
    # Brackets inside comments: [ }}
    return (values[0], label + notes)


result = pick((({second})))
'''),
    "rust": ("fixture.rs", """\
pub fn pick(index: usize) -> (i32, String) {{
    let values = [{first}, {second}];
    let label = "café ] (";
    let raw = r#" [ }} " ) "#;
    // Brackets inside comments: [ }}
    match values[index % values.len()] {{
        value if value > 0 => (value, format!("{{label}}{{raw}}")),
        value => (value, String::new()),
    }}
}}
"""),
    "nix": ("default.nix", """\
let
  values = [ {first} {second} ];
  label = "café ] (";
  notes = ''
    A literal [ and }} with interpolation: ${{label}}
  '';
  # Brackets inside comments: [ }}
in {{
  inherit label notes;
  nested = {{ item = (builtins.elemAt values 0); }};
}}
"""),
    "bash": ("fixture.sh", """\
#!/usr/bin/env bash
values=({first} {second})
pick() {{
  local label="café ] ("
  # An unmatched bracket: ]
  printf '%s\\n' "${{values[0]}} $((1 + (2))) $label"
}}
pick
"""),
    "javascript": ("fixture.js", """\
export function pick(index) {{
  const values = [{first}, [{second}, index]];
  const label = `café ] (${{values[1][0]}})`;
  const pattern = /[)\\]]+/u;
  return {{ value: values[0], label, pattern }};
}}
"""),
    "tsx": ("fixture.tsx", """\
export function Label({{ value }}: {{ value: number }}) {{
  const values = [{first}, [{second}, value]];
  return (
    <section title="café ] (">
      <span>{{values[1][0]}} / {{value}}</span>
      {{/* Unmatched bracket: ] */}}
    </section>
  );
}}
"""),
    "html": ("fixture.html", """\
<!doctype html>
<main>
  <p title="café ] (">Value</p>
  <style>
    .label[data-kind="active"] {{ color: rgb({first}, {second}, 0); }}
  </style>
  <script>
    const list = [{first}, [{second}, 0]];
    const label = `café ] (${{list[1][0]}})`;
  </script>
</main>
"""),
    "css": ("fixture.css", """\
@media (min-width: 32rem) {{
  .label[data-kind="active"] {{
    color: rgb({first}, {second}, 0);
    content: "café ] (";
    /* Unmatched bracket: ] */
  }}
}}
"""),
    "json": ("fixture.json", """\
{{
  "label": "café ] (",
  "values": [{first}, [{second}, true]],
  "extra": {{ "enabled": false }}
}}
"""),
    "toml": ("fixture.toml", '''\
[[examples]]
label = "café ] ("
values = [{first}, [{second}, 0]]
settings = {{ enabled = true }}
notes = """A stray ]
on one line and ( on another."""
'''),
    "yaml": ("fixture.yaml", """\
examples:
  - label: "café ] ("
    values: [{first}, [{second}, 0]]
    settings: {{ enabled: true }}
    note: 'closing )'
    script: |
      echo 'a stray ] and ( in a block scalar'
"""),
}

# Each triple describes the actual delimiter tokens and intervening text.
DELIMITED_EXAMPLES = {
    "c": (("(", "int value", ")"), ('"', "café ] (", '"'), ("'", "]", "'")),
    "lua": (("[=[", " another ) } [ ", "]=]"), ("(", "values[2]", ")"), ("'", "]", "'")),
    "typescript": (("<", "T", ">"), ("[", "0", "]"), ("`", "café ] (${values[1][0]})", "`")),
    "typst": (("$", " (a + b) / c ", "$"), ("(", "value", ")"), ('"', "café ] (", '"')),
    "lean": (("(", "value : Nat", ")"), ("'", "]", "'"), ('"', "café ] (", '"')),
    "cpp": (("<", "int, 2", ">"), ('"', "café ] (", '"'), ("[", "0", "]")),
    "python": (("[", "0", "]"), ('"""', "Literal text with a stray [ and }.", '"""'), ("(", "index: int", ")")),
    "rust": (("(", "index: usize", ")"), ('r#"', ' [ } " ) ', '"#'), ("[", "index % values.len()", "]")),
    "nix": (("{", " item = (builtins.elemAt values 0); ", "}"), ('"', "café ] (", '"'), ("${", "label", "}")),
    "bash": (("[", "0", "]"), ('"', "café ] (", '"'), ("(", "2", ")")),
    "javascript": (("[", "0", "]"), ("`", "café ] (${values[1][0]})", "`"), ("(", "index", ")")),
    "tsx": (("[", "0", "]"), ('"', "café ] (", '"'), ("{", "value", "}")),
    "html": (("[", "0", "]"), ('"', "café ] (", '"'), ("[", 'data-kind="active"', "]")),
    "css": (("(", "min-width: 32rem", ")"), ('"', "café ] (", '"'), ("[", 'data-kind="active"', "]")),
    "json": (("{", ' "enabled": false ', "}"), ('"', "café ] (", '"'), ('"', "extra", '"')),
    "toml": (("{", " enabled = true ", "}"), ('"', "café ] (", '"'), ('"""', "A stray ]\non one line and ( on another.", '"""')),
    "yaml": (("{", " enabled: true ", "}"), ('"', "café ] (", '"'), ("'", "closing )", "'")),
}


def synthesize(rng, language):
    filename, template = SOURCES[language]
    return filename, template.format(first=rng.randrange(1, 10), second=rng.randrange(2, 100))


def omit_closer(rng, text):
    closers = list(re.finditer(r"[)\]}>](?=[; \t]*$)", text, re.MULTILINE))
    if closers:
        start, end = rng.choice(closers).span()
        return text[:start] + text[end:]
    return text
