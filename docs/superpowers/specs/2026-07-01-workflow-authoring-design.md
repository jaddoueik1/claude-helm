---
title: In-App Workflow Authoring — Design Spec
date: 2026-07-01
status: approved
scope: macOS app (Helm), with HelmCore as the pure writer/validator
supersedes: none
related: 2026-07-01-helm-workflow-engine-design.md
---

# In-App Workflow Authoring

## Summary

Helm can run workflows but cannot create them. The only code that writes a
workflow file is `WorkflowInstaller`, which drops built-ins into the *global* dir;
`WorkflowScopes` and `WorkflowResolver` only **read**. A custom workflow — or a
per-project variant of `new-feature` — must be hand-dropped as YAML into a hidden
directory.

This feature closes that gap with a **structured node builder**: a form that
authors a workflow visually (name, scope, run parameters, and a list of nodes with
recipe / needs / gate / artifact contract / advanced params) and generates the YAML
under the hood. It adds full create / edit / delete of custom definitions, scoped to
project, space, or global, with the same validation that guards a hand-written file.

This is the small authoring surface that unblocks custom workflows **ahead of** the
Phase-3 visual graph editor. It reuses the existing engine, scope layout, parser, and
UI idioms; the new code is a writer, a validator extraction, and two SwiftUI sheets.

## Goals

- Author a new workflow from a form — no hand-written YAML.
- Cover the full Phase-1 node model, enough to reproduce the flagship `new-feature`:
  run parameters, per-node recipe (skill + prompt), `needs`, gate, an inputs/outputs
  artifact contract, and per-node `model` / `effort` / `permissionMode` overrides.
- Save to any scope (project / space / global) through a predictable writer.
- Edit and delete user-authored definitions; duplicate built-ins to customize them.
- Validate in the form with the *same* rules the parser enforces, before anything is
  written; never write a file that would not parse.
- Reuse the engine, scope layout, resolver, parser, and existing UI theme/idioms.

## Non-goals (this spec)

- The Phase-3 visual drag-and-wire graph editor. This is a form, not a canvas.
- A skill-discovery subsystem. The skill field is an editable combo box with curated
  suggestions plus free text, not an enumeration of installed skills.
- Orchestrator / `.workflow` node types, budgets, worktrees (Phase 2). The builder
  authors `.session` nodes with `auto` / `manual` gates — the supported subset.
- `conditional` gates. Unsupported this version; omitted from the form entirely.
- Editing runs. This feature authors **definitions**; runs are untouched.

## Architecture

The write path mirrors the existing read path
(`WorkflowResolver` → `WorkflowParser`), split across the same `HelmCore` / `Helm`
boundary as the rest of the engine.

```
WorkflowBuilderSheet (SwiftUI, holds a draft)
        │ builds
        ▼
WorkflowDocument (draft)  ──validate──►  WorkflowValidator  (pure; extracted from parser)
        │ emit (Codable + Yams YAMLEncoder)
        ▼
   yaml string
        │ round-trip verify:  WorkflowParser.parse(yaml) must equal the draft
        ▼
WorkflowWriter (pure I/O: slug guard, dir create, atomic write, collision + built-in guard, delete)
        │
        ▼
   <scope>/workflows/<name>.yaml     (dirs from WorkflowScopes)
```

**New — `Sources/HelmCore/Workflow/`:**

- `WorkflowValidator.swift` — `validate(_ doc: WorkflowDocument) -> [WorkflowError]`,
  extracted from `WorkflowParser.validate`. Pure, order-independent list of errors.
- `WorkflowWriter.swift` — scope-aware persistence: `save`, `delete`, `path(forName:scope:)`,
  and the safe-slug guard.
- Encodable conformance added to the definition models (see *Serialization*).

**Changed — `Sources/HelmCore/Workflow/`:**

- `WorkflowParser.swift` — `validate` now delegates to `WorkflowValidator` (throws the
  first returned error to preserve today's behavior).
- `WorkflowModels.swift` — `WorkflowDocument`, `NodeDef`, `RunInput` gain `Encodable`
  (become `Codable`); `ParamSet`, `Recipe`, `Budget`, `ArtifactBinding`, `OnFailure`
  already are.

**New — `Sources/Helm/Views/Workflow/`:**

- `WorkflowLibrarySheet.swift` — lists definitions grouped by scope with row actions;
  the manage surface.
- `WorkflowBuilderSheet.swift` — the structured form (draft state, live validation).

**Changed — `Sources/Helm/`:**

- `AppState.swift` — `saveWorkflow`, `deleteWorkflow`, and
  `workflowDefinitions(forProject:)` / `workflowDefinitionsForMissionControl()` helpers
  that reuse the existing scope/resolver plumbing.
- `Views/Workflow/WorkflowsTabView.swift` and `WorkflowsMissionControlView.swift` — the
  toolbar `+` becomes a menu (**New run** · **Manage workflows…**); runs empty state
  gains an "or create a workflow" affordance.

## Data model & serialization

The builder holds a **draft `WorkflowDocument`** — the same type the parser produces.
No new draft type; the form edits a `WorkflowDocument` in place and the pure helpers
consume it, so what the builder validates is exactly what the engine will run.

### Serialization (approach A)

Definition models are currently `Decodable`-only. They gain `Encodable`:

- `NodeDef` re-flattens `ParamSet` to the node's top level on `encode`, mirroring its
  custom `init(from:)`. `nil` ("inherit") param fields emit **nothing** — the YAML
  stays minimal and the resolution cascade is respected.
- `RunInput` and `WorkflowDocument` gain straightforward `encode(to:)`.
- Emission uses Yams `YAMLEncoder`; Yams owns all string escaping, quoting, and
  multiline-scalar handling. A single leading `# Generated by Helm — safe to edit`
  comment is prepended to the string.

### Round-trip safety (the core guarantee)

Before any write, `WorkflowWriter` re-parses the emitted YAML through
`WorkflowParser.parse` and **rejects the write unless the re-parsed document equals the
draft**. A file that would not parse — or that would parse to something different — can
never reach disk, regardless of encoder subtleties. This makes serialization
correctness a testable invariant rather than a matter of trust.

## Validation

`WorkflowValidator.validate` is extracted verbatim from `WorkflowParser.validate` and
returns **all** errors (the parser keeps throwing the first, unchanged). It enforces, as
today:

- non-empty workflow name; non-empty, unique node ids;
- each node has a skill or a prompt;
- every `needs` names a known node;
- only `.session` nodes; only `auto` / `manual` gates;
- every input binding resolves to a real `"<nodeId>.<declaredOutput>"`.

The builder runs the validator on every edit and surfaces errors inline under the
offending node; **Save** is disabled while any error remains. Because the form and the
parser share one validator, a workflow that saves is a workflow that runs.

Cycle prevention is structural: `needs` may reference **earlier nodes only**, and the
inputs binding is chosen from prior nodes' declared outputs via pickers, so an invalid
`from:` string cannot be typed.

## UI

Authoring concerns **definitions**; the two existing surfaces list **runs**. Authoring
therefore gets its own entry rather than crowding the runs list or the launch sheet.

**Entry points** (identical on the project Workflows tab and top-level mission control):

- The toolbar `+` becomes a menu: **New run** (existing) · **Manage workflows…** (new).
- The runs empty state keeps "New run" as its primary action and gains a subtle
  "or create a workflow" link → the builder.

**`WorkflowLibrarySheet` (manage).** All definitions in scope, grouped by scope with the
existing badge/color. Row actions follow the CRUD rule:

- **User-authored file** → `Edit` · `Duplicate` · `Delete`.
- **Shipped built-in** (`name ∈ BuiltInWorkflows.all`) → `Duplicate` only, with a subtle
  "built-in" tag.
- Header button: **＋ New workflow**.

**`WorkflowBuilderSheet` (structured form).** Opened by New / Edit / Duplicate.

```
┌ New workflow ─────────────────────────────────────────┐
│ Name  [ my-flow ]     Description [ ... ]              │
│ Scope ( )Project (o)Space ( )Global   Project[ Helm v]│
│                                                        │
│ RUN PARAMETERS                                    [＋] │
│  • feature   prompt["What are we building?"]  [x]req  │
│                                                        │
│ NODES                                             [＋] │
│ ┌ spec ───────────────────────────────── [↑][↓][🗑] ┐ │
│ │ recipe  skill[ brainstorming ▾]  prompt[ ... ]    │ │
│ │ needs   [ (none)         ▾]   gate [ manual ▾]    │ │
│ │ Outputs   spec = [docs/.../specs/*-design.md] [＋]│ │
│ │ Inputs    (none)                              [＋]│ │
│ │ ▸ Advanced  model[sonnet▾] effort[high▾] perm[…▾] │ │
│ └───────────────────────────────────────────────────┘ │
│ ┌ plan ─ needs[spec] … inputs: spec ← spec.spec ─────┐ │
│  …                                                     │
│ ⚠ node 'plan' input binds to unknown output           │
│                              [ Cancel ]  [ Save ]      │
└────────────────────────────────────────────────────────┘
```

Form details:

- **Scope** picker sets the target dir and reveals a second picker only when one is
  needed: **project** scope shows a project picker (whose owning space is derivable but
  unused for the write); **space** scope shows a space picker; **global** shows neither.
  Each maps directly to a `WorkflowScopes` argument (`projectPath`, `spaceID`, or the
  global dir).
- **Skill** is an editable combo box: curated suggestions (`brainstorming`,
  `writing-plans`, `executing-plans`, `systematic-debugging`,
  `test-driven-development`, `requesting-code-review`) plus any free-typed name.
- **`needs`** is a multi-select over earlier node ids only.
- **Inputs** binding is two pickers — *this input name* ← *(node ▾).(output ▾)* —
  populated from prior nodes' declared outputs.
- **`gate`** offers `auto` / `manual` only.
- **Advanced** is collapsed by default; a field left at "inherit" writes nothing.
- Node reorder / delete via row controls. Styling reuses `Theme`, `.helmPrimary` /
  `.helmSoft`, and the scope pill colors from `WorkflowLaunchSheet`.

Clicking Save persists via the writer and dismisses; the new definition immediately
appears in both the library and the launch sheet (they share the resolver plumbing).

## Writer semantics & safety

`WorkflowWriter` is the only code that writes definition files. It takes a
`WorkflowScopes` and exposes `save(document:scope:overwriting:) throws -> URL`,
`delete(location:) throws`, and `path(forName:scope:) -> URL`.

- **Identity & filename.** The file is `<name>.yaml`; the workflow's `name` is its
  identity, matching how `WorkflowResolver` derives name from filename.
- **Safe slug.** `name` must match `[a-z0-9-]+`, be non-empty, and contain no path
  separators (same spirit as `RemoteServer.isSafeDirName`), validated before write so a
  name can never escape its scope dir.
- **Collision policy.** New / Duplicate into a scope where `<name>.yaml` already exists
  is **blocked** ("a workflow named *x* already exists in *<scope>*") — never a silent
  overwrite. `overwriting:` is true only for the exact file being edited.
- **Rename during edit.** Treated as a new file; the old file is left in place and can be
  removed with Delete. (No implicit cross-name move.)
- **Built-in protection.** A shipped built-in (`name ∈ BuiltInWorkflows.all` in the
  global dir) is Duplicate-only in the UI and the writer refuses to overwrite it,
  keeping `WorkflowInstaller`'s idempotent re-install honest. Customizing `new-feature`
  means duplicating it into project/space scope, where precedence (project ▸ space ▸
  global) makes the copy win.
- **Delete.** Removes the YAML file after a confirm dialog; offered only for
  user-authored files. Runs are unaffected — they reconstruct from `run.json`, not the
  definition — so deleting a definition never breaks a live or historical run.
- **Atomicity.** Creates the scope dir if absent
  (`createDirectory(withIntermediateDirectories:)`) and writes atomically (`.atomic`),
  mirroring `WorkflowInstaller`.

## Error handling

- **Invalid draft** — Save is disabled; `WorkflowValidator` errors show inline. The
  writer also validates defensively and throws if called with an invalid document.
- **Name collision** — writer throws a typed error; the sheet shows it next to the name
  field and keeps the sheet open.
- **Unsafe name** — writer throws before any filesystem call.
- **Built-in overwrite attempt** — writer throws; the UI never offers Edit/Delete on a
  built-in, so this is a defense-in-depth guard.
- **Round-trip mismatch** — writer throws an internal error and writes nothing; this
  indicates an encoder bug and is covered by tests, not expected in the field.
- **Filesystem failure** (permissions, disk) — writer surfaces the underlying error; the
  sheet reports it and stays open.

## Testing strategy

All logic lives in pure `HelmCore` pieces and is TDD'd first. The SwiftUI sheets stay
thin and are manual-verified, consistent with Phase 1C.

**Pure unit tests (`Tests/HelmCoreTests/Workflow/`):**

- **`WorkflowValidator`** — table-driven over duplicate node id, unknown `needs`, input
  bound to unknown output, empty recipe, unsupported node type / gate. A test asserts
  `WorkflowParser` still rejects the same cases (extraction is behavior-preserving).
- **Serialization round-trip** — for a set of drafts (minimal single-node; the full
  `new-feature` shape with run-params, inputs/outputs, per-node `model: opus`, advanced
  params; prompts containing colons, quotes, and newlines),
  `parse(encode(doc)) == doc`.
- **`Codable` symmetry** — `NodeDef` re-flattens `ParamSet`; `nil` fields emit nothing
  (assert the key is absent from the YAML and the re-parsed field is still `nil`).
- **`WorkflowWriter`** (against a `tmp` dir) — writes to the correct scope path; creates
  missing dirs; blocks a same-scope collision; refuses to overwrite a built-in; allows
  `overwriting:` for the edited file; rejects unsafe names (`../`, empty, spaces,
  uppercase); delete removes the file; delete of a missing file errors cleanly.
- **Safe slug** — its own small table.

**Manual verification (recorded in the plan):** open the builder from both surfaces;
author a 2-node workflow with an input binding; save to project scope; confirm it lists
in the launch sheet and runs; edit it; duplicate built-in `new-feature` into project
scope and confirm precedence makes the copy win; delete a custom one.

**Regression guard:** the full existing suite (159 tests) stays green — especially the
parser tests, since validation is being refactored out of the parser.

## File map

**New — `Sources/HelmCore/Workflow/`:** `WorkflowValidator.swift`, `WorkflowWriter.swift`.

**Changed — `Sources/HelmCore/Workflow/`:** `WorkflowParser.swift` (delegate to
validator), `WorkflowModels.swift` (add `Encodable`).

**New — `Sources/Helm/Views/Workflow/`:** `WorkflowLibrarySheet.swift`,
`WorkflowBuilderSheet.swift`.

**Changed — `Sources/Helm/`:** `AppState.swift` (writer glue + definition-list helpers),
`Views/Workflow/WorkflowsTabView.swift`, `Views/Workflow/WorkflowsMissionControlView.swift`
(toolbar menu + empty-state affordance).

**New tests — `Tests/HelmCoreTests/Workflow/`:** `WorkflowValidatorTests.swift`,
`WorkflowSerializationTests.swift`, `WorkflowWriterTests.swift`.

## Open questions / risks

- **Encoder formatting.** Yams `YAMLEncoder` controls key order and style; output is
  valid and editable but not hand-tuned. Round-trip verification guarantees correctness;
  prettiness is accepted as-is (a hand-rolled emitter was the considered alternative and
  declined for this scope).
- **Space picker source.** Space scope needs a target space; the builder's space picker
  lists `workspace.spaces`. When the builder is opened from a project tab, it defaults
  the scope to `project` with that project preselected, so the space picker only matters
  for explicitly space-scoped authoring.
- **Skill-name accuracy.** Free-typed skill names are not verified against installed
  skills (non-goal). A mistyped skill fails at run time, not author time — acceptable for
  this surface; skill discovery is a later enhancement.
