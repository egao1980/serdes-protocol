# serdes-protocol

CLOS **serialize / deserialize** protocol for [cl-stack](https://github.com/egao1980/cl-stack) — whole-value, Gray streams, JSONL, event/pull parse.

| System | Role | OCI |
|--------|------|-----|
| `serdes-protocol` (`stack-serdes`) | Format registry, Gray streams, JSONL, event GFs, media types | **0.7.0** |
| `serdes-protocol/encoding` | encoding-protocol's transfer encodings as formats: `:base64` `:base64url` `:base32` `:base32hex` `:base16` (`:hex`) `:quoted-printable` `:rle` `:html` `:html-attribute` | in `serdes-protocol` |
| `sexp-protocol` | `:sexp` implementor with safe reading by default | **0.9.0** |

JSON implementor: [`json-protocol`](https://github.com/egao1980/json-protocol) **0.2.0** (hard-depends this package).

**Cookbook:** [serdes.md](https://github.com/egao1980/cl-stack/blob/main/docs/cookbooks/serdes.md) · Brief: [serdes.md](https://github.com/egao1980/cl-stack/blob/main/docs/capabilities/serdes.md)

```lisp
(asdf:load-system "json-backend-jzon")   ; registers :json
(asdf:load-system "sexp-protocol")       ; registers :sexp
(asdf:load-system "serdes-protocol/encoding") ; registers :base64 and the others

(stack-serdes:encode ht :format :json)
(stack-serdes:map-jsonl #'print source :format :json)
(stack-serdes:with-event-parser (p #p"big.json" :format :json)
  (stack-serdes:parse-next-event p))               ; file closed on exit
(stack-serdes:format-media-type :json)              ; "application/json"
(stack-serdes:find-format-for-media-type "application/cbor")
```

Implementors call `register-format` (optionally `:media-type` / `:binary`). Binary formats default Gray streams to `(unsigned-byte 8)`.

Closing a stream created by `make-input-stream` or `make-output-stream` closes both the wrapper and its underlying stream. The first `close` forwards `:abort`. Subsequent calls leave both streams closed.

**Errors** (0.3.0): `encode` / `decode` let a `serdes-error` through as signalled and turn any other backend `error` into `serdes-encode-error` / `serdes-decode-error`, signalled where the backend signalled it. The original is `serdes-error-cause`, and the backend's restarts stay active and associated, so a `handler-bind` around `decode` can invoke them: `(invoke-restart 'skip)`, `(use-value v e)`. The rules are in the header of `src/protocol.lisp`.


**SEXP value streams** (sexp-protocol 0.5.1) read one complete expression per call to `stream-decode-value`. Strings and lists may span lines. Both the plain and safe readers return `:eof` between values at the end of input and signal `serdes-decode-error` for an unfinished value. JSONL still reads one record per line.

**Event parsers** (0.4.0): `close-event-parser` releases what the parser opened (the file for a pathname source); a caller's stream stays open. `with-event-parser` and `map-events` close on exit and unwind. A parser from `make-event-parser` is the caller's to close. Backends that own resources add a `close-event-parser` method.

**SEXP safe read** (`sexp-protocol` 0.4.0): `(safe-read-sexp source :symbols '(permit :confined))` reads untrusted text with Eclector and never interns or evaluates. Unknown symbols read as strings (or refuse with `:unknown-symbol :error`). 0.5.0: `:unknown-symbol` also takes a function `(name keywordp)`; its value is the datum, e.g. `(lambda (n k) (declare (ignore k)) (string-downcase n))` reads `plan-mode` as `"plan-mode"` while `"MyPolicy"` keeps its case. `pkg::x`, `#.`, `#S`, `#+`/`#-`, `#:`, labels, other `#` macros, backquote and nesting past `:max-depth` (default 1000, or 64 on ABCL to leave room on the JVM stack for error handling) signal `sexp-unsafe-syntax` (a `serdes-decode-error`; `sexp-unsafe-syntax-reason`), with `use-value` for all but `:depth`. `(make-sexp-backend :safe t)` / `(use-sexp-backend :safe t)` decode through it; `backend-decode` takes the same keys.

**Reading from a live stream (sexp-protocol 0.9.0)**

Use `(safe-read-sexp stream :preserve-whitespace t)` when the sender waits for a reply. A list or string returns at its closing delimiter. A bare token still needs a delimiter or EOF. The next read sees any trailing whitespace. The default keeps the whitespace behavior of `cl:read`.

**0.8.0 (sexp-protocol):**
- Stream sources have a length cap (#40): one `safe-read-sexp` takes at most `:max-length` characters from a stream (default `*sexp-max-length*`, 16 Mi; `nil`: no cap). The next one signals `sexp-limit-error` (a `sexp-unsafe-syntax`, reason `:input-length`; `sexp-limit-error-limit` → `:max-length`, `sexp-limit-error-value` → the cap; no `use-value`). An endless string, token or list from a peer stops there. Strings and octet vectors are in memory already and are not counted.
- `make-sexp-backend`, `use-sexp-backend` and `backend-decode` take `:max-length`; a backend made without it reads `*sexp-max-length*` when it decodes, so `stream-decode-value` is capped too.

**0.7.0 (sexp-protocol):**
- Safe read stays linear in time and memory (#38). A `#(` / `#*` length prefix must equal the element count (`:vector-length`): `#3000000(0)` no longer allocates. Number tokens and `#b` / `#o` / `#x` / `#r` digits stop at `:max-digits` (default 10000, `:digits`); a `#` numeric argument longer than that refuses with `:numeric-argument` (no `use-value`).
- `:eof-error-p nil` / `:eof-value` (#37), as `cl:read`: only whitespace and comments left gives `eof-value`; input cut inside a datum still signals `serdes-decode-error` (cause an `end-of-file`).
- `make-sexp-backend`, `use-sexp-backend` and `backend-decode` take `:max-digits`.

**0.6.0 / 0.5.0 (2026-12-17 review):**
- The registered `:sexp` backend reads safely by default (#34). `(make-sexp-backend :safe nil)` keeps `cl:read`, for trusted text only. Loading `sexp-protocol` registers `:sexp` and no longer sets `*serdes-format*` / `*serdes-backend*`; `(use-sexp-backend)` selects it.
- Lists stay lists (#33): only hash tables and alists encode as `(:object …)`, and only `(:object …)` decodes to a hash table. Plists are lists, as in JSON.
- A float exponent past 1000 refuses with reason `:exponent` instead of hanging (#32).
- `with-event-parser` / `map-events` take `:max-depth` / `:max-string-length`; `map-jsonl` / `do-jsonl` take `:max-line-length` and skip blank lines (#35).
- A format name that names no format is not interned as a keyword (#35).

**`serdes-protocol/encoding`** (0.7.0) is what `encoding-protocol/serdes` was: `(stack-serdes:encode #(1 2 3) :format :base64)` → `"AQID"`. `make-rfc4648-serdes-backend` and `use-rfc4648-serdes-backend` are in the package `serdes-protocol/encoding` now.

Object streams without formats → [`io-protocol`](https://github.com/egao1980/io-protocol).

## Reference events and partial documents (0.6.0)

Issues #47, #48. Brief: [docs/refs-partial.md](docs/refs-partial.md).

```lisp
(serdes:decode source :format :json :partial t)        ; → (values value incomplete)
(serdes:decode-octets octets :format :yaml :partial t) ; same
(serdes:with-event-parser (p source :format :json :partial t) …)
(serdes:map-events fn source :format :yaml :partial t :aliases :reference)
(serdes:event-parser-incomplete p)                     ; after EOF: the closed condition or NIL
(serdes:close-document &optional condition)            ; restart function, as CL:CONTINUE
```

Conditions:

```text
serdes-decode-error
└── serdes-parse-error      position line column  (readers serdes-parse-error-*; NIL when unknown)
    └── serdes-syntax-error eof-p                (reader serdes-syntax-error-eof-p)
```

POSITION is a 0-based character offset, LINE 1-based, COLUMN 0-based. EOF-P is true when the input ended inside a document, false for a character the grammar rejects. A syntax error is a `serdes-error`, so `decode` passes it untranslated.

**Reference events.** `:aliases :reference` on `make-event-parser`, `with-event-parser`, `map-events` asks for two more event kinds. `:anchor` (value: the anchor name) comes right before the first event of the node it names. `:reference` (value: the anchor name) stands where a whole node would. A reference names the most recent anchor of that name in the same document; anchors reset at each new root. `:replay` (default) gives the 0.5.0 events. Anything else is a `type-error`.

**Partial documents.** A parser that signals a `serdes-syntax-error` and has a document to close offers the `close-document` restart, associated with the condition. Invoking it returns what was read, open strings and collections closed at the cut point. `decode :partial t` is a `handler-bind` that invokes it when offered and declines otherwise; it returns the primary value and INCOMPLETE (the closed condition or NIL). `:partial nil` returns the backend's values unchanged. Limit errors are never closed. An event parser made with `:partial t` emits the end events of the open collections at the cut, then EOF; `event-parser-incomplete` (default method NIL) then gives the condition.

**What the protocol does and what the backends do.** serdes passes `:aliases :reference` and `:partial t` to `backend-make-event-parser` only when asked, so existing methods keep working with the defaults. A backend that supports them adds `aliases` / `partial` to its method's `&key`; one that does not fails with an unknown-keyword `program-error` when asked. The format backends (json-protocol, yaml-protocol) own the closing-off rules, emit the reference events, offer `close-document` and specialise `event-parser-incomplete`. serdes does not check, filter or rewrite the events.

## License

MIT — see [LICENSE](LICENSE).
