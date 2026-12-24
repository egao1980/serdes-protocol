# Reference events and partial documents (serdes-protocol #47, #48)

Contract for team-solve. Tests: `tests/refs-partial-test.lisp` (failing until built).
Format sides: json-protocol#93, yaml-protocol#63 and #64 (their own `docs/refs-partial.md`).

User request (2026-12-24):

- "add to yaml event protocol - recursive aliases are just references and we can have a reference event."
- "On malformed documents - both json and yaml - add mode that allows partial document to be parsed (effectively closing off the unbalanced \", (, [, { etc)".

## A. Reference events (#47)

### API

- Two event kinds, returned by `parse-next-event` like the others:
  - `:anchor`, value the anchor name (a string). It comes right before the first event of the node it names: a `:value`, `:begin-array` or `:begin-object`.
  - `:reference`, value the anchor name. It stands where a whole node would: an array element, an object member's value, a root.
- `make-event-parser`, `with-event-parser`, `map-events` take `:aliases`, `:replay` (default) or `:reference`; anything else is a `type-error`.
  - `:replay`: the events of 0.5.0. No `:anchor` / `:reference`.
  - `:reference`: the backend emits `:anchor` / `:reference` where the format has anchors and aliases.
- `backend-make-event-parser` keeps its lambda list (`&key max-depth max-string-length`). The façade passes `:aliases :reference` only when asked; with `:replay` it passes nothing. So the existing csv, xml, json and yaml methods keep working unchanged.
- A backend that supports the option adds `aliases` to its method's `&key`. A backend of a format without aliases (JSON) accepts the key and never emits the events. A backend that does not accept it fails with SBCL's unknown-keyword `program-error` when asked for `:reference`.

### Locked

- Names, not ids: a reference names the most recent anchor of that name in the same document, as in YAML. A consumer keeps a name → object table, binds the object at `:anchor` before filling it, and puts that same object at each `:reference`. That rebuilds shared and circular structure.
- No document events: anchors reset at each new root (a root ends when the depth is back to 0).
- The façade does not check, filter or rewrite these events.

## B. Partial documents (#48)

### API

```lisp
(serdes:decode source :format :json :partial t)        ; → (values value incomplete)
(serdes:decode-octets octets :format :yaml :partial t) ; same
(serdes:with-event-parser (p source :format :json :partial t) …)
(serdes:map-events fn source :format :yaml :partial t :aliases :reference)
(serdes:event-parser-incomplete p)                     ; after EOF: the closed condition or NIL
(serdes:close-document &optional condition)            ; restart function, as CL:CONTINUE
```

Conditions (new, exported):

```text
serdes-decode-error
└── serdes-parse-error      position line column  (readers serdes-parse-error-*; NIL when unknown)
    └── serdes-syntax-error eof-p                (reader serdes-syntax-error-eof-p)
```

- `serdes-parse-error` is the first slice of #46 question 3: the shared parse-error base. POSITION is a 0-based character offset into the decoded text, LINE 1-based, COLUMN 0-based (yaml-protocol's convention). #41's limit condition can join it later; it never becomes a syntax error.
- `serdes-syntax-error`: the text is not well formed at POSITION. EOF-P is true when the input ended inside a document (truncation), false for a character the grammar rejects (malformed).
- A format's syntax error inherits it (`json-syntax-error`, `yaml-syntax-error`). Being a `serdes-error`, it passes `serdes:decode` untranslated: no `serdes-error-cause` wrapper. Handlers for `json-parse-error` / `yaml-parse-error` still see it.

Restart `close-document`:

- A parser offers it, associated with the condition, when it signals a `serdes-syntax-error` and has a document to close. Invoking it (no arguments) makes the parser return what it has read, with the open strings and collections closed at the cut point (the error position; the end of input for EOF-P). Text after the cut is ignored. The closing-off rules are the format's (json-protocol and yaml-protocol briefs).
- Never offered for limit errors, duplicate names, unknown aliases or other non-syntax errors. Never offered when no value began before the cut (empty input, a lone `tru`): there is nothing to return, and the error stands.
- Strict `decode` offers it too: a handler can choose to close one document.
- `(close-document &optional condition)` invokes the most recent active `close-document` restart (associated with CONDITION when given), and returns NIL when there is none, as `cl:continue`.

`decode` / `decode-octets` `:partial`:

- `nil` (default): unchanged, values as the backend returns them.
- `t`: a thin layer over the restart. A `handler-bind` for `serdes-syntax-error` invokes `close-document` when it is offered for that condition, and declines otherwise. Returns exactly two values: the backend's primary value and INCOMPLETE, the `serdes-syntax-error` that was closed, or NIL when the document was complete. Further backend values (yaml's RAW) are dropped.
- A backend that offers no `close-document` fails as in strict mode. No backend key is involved.

Event parsers `:partial`:

- Passed to `backend-make-event-parser` as `:partial t` only when true; nothing otherwise (as `:aliases`).
- A backend that supports it, at the cut point, emits the end events of the open collections, then EOF. `event-parser-incomplete` (new generic; default method NIL) then returns the closed condition; NIL while reading and for a complete document.
- The events of a partial document are the events of the value partial `decode` returns (same text, same backend family). A key with no value is never emitted.
- Strict event parsers need not offer `close-document`: events already returned cannot be taken back, so a backend closes only in `:partial t` mode.

### Locked

- One knob, `:partial t`, closes at the end of input and at the first syntax error. Python and Node libraries close only at the end of input (below); this mode covers both truncated and malformed text, as asked.
- Limits stay in force in partial mode: past one, the limit error is signalled, never closed.
- `:partial` and `:aliases` combine.

## Prior art (recorded 2026-12-24)

Probe scripts: json-protocol `tools/gen-partial-reference.py` (Python), Node probe run by hand.

| Library | Mode | Strings cut short | `tru` / `nul` | `1.` / `1e` | Key without value | Malformed mid-document | Reports incomplete |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Python `jiter` `partial_mode='trailing-strings'` | end of input | kept | dropped | dropped | dropped | error | no |
| Python `jiter` `partial_mode='on'` | end of input | dropped | dropped | dropped | dropped | error | no |
| Python `partial-json-parser` (`Allow` flags per type) | end of input | kept | completed (`true`) | `1` | dropped | error | no |
| Node Vercel AI SDK `parsePartialJson` (`fixJson` then `JSON.parse`) | end of input | kept, cut `\u` escape fails | completed | `1` | dropped | `failed-parse` | `state: repaired-parse` |
| Node `partial-json` | end of input | kept | completed | dropped | dropped | `[1, @, 2]` → `[1]` | no |
| Node `best-effort-json-parser` | best effort | kept | completed | `1` | dropped | `@` read as a string | logs extra tokens |
| Java Jackson / Gson | none | — | — | — | — | — | non-blocking parser feeds bytes, closes nothing |

JSON rules follow `jiter` `trailing-strings`: 22 of the 25 locked JSON cases agree with it; the 3 others are mid-document errors, where jiter has no partial result. `partial-json-parser` agrees on 16 of 25.

## For the user to confirm

1. `:partial t` also closes at the first syntax error (Python/Node close only truncation). A second value `:eof` was left out.
2. JSON drops half literals and half numbers (`[tru` → `[]`, `[1.` → `[]`), as jiter; partial-json-parser and the AI SDK complete them (`true`, `1`).
3. Syntax errors become `serdes-error`s, so `serdes:decode` passes them untranslated (no `serdes-error-cause` wrapper for malformed JSON / YAML any more).
4. A backend asked for `:aliases :reference` or `:partial t` that does not support them fails with an unknown-keyword `program-error`, not a serdes condition.
5. References carry the anchor name, not a numeric id; anchors are announced for every `&` in the source, referenced or not.

## Done when

- `tests/refs-partial-test.lisp` passes; the full suite stays green.
- README and `.asd` version (minor: 0.6.0); capability brief section in cl-stack `docs/capabilities/serdes.md` (docs PR).
- Demo row in cl-stack-demos `harness/serdes`, with the format sides.
