---
system: serdes-protocol
test-system: serdes-protocol/tests
brief: docs/refs-partial.md
---

Implement reference events (egao1980/serdes-protocol#47) and the partial-document surface (egao1980/serdes-protocol#48), exactly as `docs/refs-partial.md` locks them.

- `:aliases :replay | :reference` and `:partial` on `make-event-parser`, `with-event-parser`, `map-events`; passed to `backend-make-event-parser` only when not the default. The generic's lambda list stays.
- Conditions `serdes-parse-error` (position, line, column) and `serdes-syntax-error` (eof-p), readers exported.
- Restart `close-document` and the function `close-document &optional condition`.
- `decode` / `decode-octets` `:partial t` → `(values value incomplete)`, a handler over the restart.
- Generic `event-parser-incomplete`, default method NIL.
- Exports in `src/package.lisp`, docstrings, README section, `.asd` 0.6.0.

Done when `tests/refs-partial-test.lisp` passes and the full suite stays green. Do not edit `tests/`, this file or `docs/refs-partial.md`.
