# Dictation Text Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Drop filler words, add spoken brackets/quotes/dash/ellipsis, make each phrase one undo step, start Org/Markdown headings and list items by voice, and let "literal" type a command's words.

**Architecture:** All in `dictate.el`'s text path: `dictate--process-text` (fillers), `dictate-commands` + `dictate--parse-commands` + `dictate--run-command` + `dictate--fit` (punctuation, literal, a new WHERE kind `text` for headings/items), and `dictate--insert` (undo boundaries).

**Tech Stack:** Emacs Lisp 27.1+, ERT.

**Spec:** `docs/superpowers/specs/2026-12-09-dictation-text-design.md`

## Global Constraints

- `Package-Requires: ((emacs "27.1"))`; byte-compile with zero warnings (`emacs -Q --batch -L . -f batch-byte-compile dictate.el; rm -f dictate.elc`).
- Internal symbols `dictate--`; messages start `"Dictate: "`; checkdoc-clean docstrings; plain second-person prose (repo CLAUDE.md "Style").
- Every user-visible change updates: docstrings + header commentary, README (voice-command table, settings table), `doc/dictate.texi` (chapter, settings, `@vindex`/`@findex`/`@cindex`), then `make info`.
- Tests use the default `dictate-commands`; new options with user-visible effects get no special test default unless they touch the user's files/devices (these don't).
- Commit only when the user asks; work on `main` in place.
- Known flaky test: `dictate-test-replay-and-retranscribe` (~1 in 3–5); a lone failure of it is not a regression.

## Review Focus

1. **User's own `dictate-commands`** (`~/.emacs.d/lisp/my-init-tools.el` appends `("comma" "," t)`, `("kolon" ":" t)`, `("add a task" my/dictate-task rest)` to a copy of the defaults): the new defaults and the `text` kind must not break `rest` or `t` entries.  → Task 4 test `dictate-test-text-commands-with-rest`.
2. **Literal before a command at the very end of a phrase** ("last menstrual literal period."), with the model's own full stop after it: types "last menstrual period." with exactly one full stop.  → Task 2 `dictate-test-literal`.
3. **Read-only buffer / kill ring**: headings and items in a read-only buffer must not error; their words go to the kill ring as text.  → Task 4 `dictate-test-heading-read-only`.
4. **Open mark at a line start** ("new line open paren see above close paren"): no stray leading space.  → Task 2 `dictate-test-brackets-and-quotes`.
5. **"delete that" after a heading or item** removes it like any phrase.  → Task 4 `dictate-test-heading-delete-that`.

---

### Task 1: Filler words

**Files:** Modify `dictate.el` (option under `;;;;; Text`; `dictate--process-text`; `dictate--correct-transcript`); Test `test/dictate-test.el`.

**Interfaces:**
- Produces: `defcustom dictate-filler-words` `(repeat string)`, default `("um" "uh" "er" "erm" "hmm" "mm")`; `(dictate--remove-fillers TEXT)` → string.

- [ ] **Step 1: Failing tests**
  - `dictate-test-remove-fillers`: `"Um, the patient is stable."` → `"The patient is stable."`; `"So, um, the patient"` → `"So the patient"`; `"The pain is, uh, sharp."` → `"The pain is sharp."`; `"Hmm."` → `""`; `"An umbrella, erm, yes"` → `"An umbrella yes"` (whole words only: "umbrella" stays); `"Mm. Then he left."` → `"Then he left."`; with `dictate-filler-words` nil, text unchanged.
  - `dictate-test-fillers-before-commands`: `(dictate--insert "Um, new line." session)` in an empty buffer gives `"\n"` (the filler goes before commands are looked for).
- [ ] **Step 2: Run** `make test` → the two FAIL (void-function).
- [ ] **Step 3: Implement** `dictate--remove-fillers` (earwig's two passes: sentence start with capital handover, then elsewhere with surrounding commas; collapse double spaces); call it first in `dictate--process-text`, and on each non-timing line in `dictate--correct-transcript` (which must then also run when there are fillers but no corrections).
- [ ] **Step 4: Run** `make test` → pass; byte-compile silent.
- [ ] **Step 5: Docs** — option docstring; README settings row and a line under "Fixing what it gets wrong"; manual settings `@vindex` entry and a sentence in the Corrections section.

### Task 2: Spoken punctuation and "literal"

**Files:** Modify `dictate.el` (`dictate-commands` default; `dictate--fit`; `dictate--run-command`; `dictate--parse-commands`; new option `dictate-literal-word` under `;;;;; Text`); Test `test/dictate-test.el`.

**Interfaces:**
- Produces:
  - New default entries, all WHERE `t`: `("open paren" " (" t)`, `("close paren" ")" t)`, `("open quote" " \"" t)`, `("close quote" "\"" t)`, `("em dash" "—" t)`, `("ellipsis" "…" t)`, `("dot dot dot" "…" t)`.  Convention (documented in the `dictate-commands` docstring): a string starting with a space keeps one space before it (none at a line start or after whitespace/an opening bracket); other strings attach to the word before.
  - `dictate--fit`: a `"` or `'` before point counts as an opening mark (no space) only when the character before it is whitespace, a line start or an opening bracket; otherwise it is a closing mark (space added).  `—` before point: no space.
  - `defcustom dictate-literal-word` `(choice string (const nil))`, default `"literal"`.

- [ ] **Step 1: Failing tests**
  - `dictate-test-brackets-and-quotes` (empty buffer, `:live t`): phrase `"Chest pain open paren see above close paren today."` → `"Chest pain (see above) today."`; next phrase `"He said open quote no close quote and left."` appended → `"… He said \"no\" and left."`; `"Worse em dash much worse."` → `"Worse—much worse."`; `"Wait dot dot dot then."` → `"Wait… then."`; in a fresh buffer `"New line, open paren, see above, close paren."` → `"\n(see above)"` with no space before `(`.
  - `dictate-test-literal`: `"Last menstrual literal period."` → buffer `"Last menstrual period."` (one full stop); `"A literal new line."` → `"A new line."`; `"Literal new line."` (whole phrase) → `"New line."`; `"A literal translation."` → `"A literal translation."`; `(dictate--parse-commands "say literal comma here")` has no `(command . ",")` item; with `dictate-literal-word` nil, `"A literal new line."` → buffer `"A literal\n"` (the command runs).
  - Existing `dictate-test-parse-commands`, `dictate-test-commands-in-buffer`, `dictate-test-no-double-punctuation` still pass.
- [ ] **Step 2: Run** `make test` → new tests FAIL.
- [ ] **Step 3: Implement**
  - `dictate--run-command`: for a string starting with `" "`, after deleting the spaces before the marker, insert the space only when the char before is not whitespace, a line start, or one of `( [ { " “`.
  - `dictate--fit`: the quote rule above; add `?—` to the no-space-after list.
  - Literal: before matching in `dictate--parse-commands`, find `LITERAL-WORD[ ,]+WORDS` where WORDS match any command (`dictate--command-regexp`, case-insensitive), and replace that span by the command words joined with a placeholder char (e.g. U+E000) so no command regexp matches them; drop the literal word; restore spaces in every returned string (and in `rest` text).
- [ ] **Step 4: Run** `make test` → pass; byte-compile silent.
- [ ] **Step 5: Docs** — `dictate-commands` docstring (space convention); header commentary command list; README voice-command table (new rows, "literal"), settings row `dictate-literal-word`; manual Punctuation section, a "Typing a command's words" paragraph, `@vindex dictate-literal-word`, `@cindex literal`.

### Task 3: One undo step per phrase

**Files:** Modify `dictate.el` (`dictate--insert`); Test `test/dictate-test.el`.

**Interfaces:** none new.

- [ ] **Step 1: Failing test** `dictate-test-undo-per-phrase`: temp buffer with `(buffer-enable-undo)`, insert `"Notes:"`, `(undo-boundary)`; session at end, `:live t`; `(dictate--insert "The heart pumps." s)`, `(dictate--insert "blood to the lungs." s)` (this joins: deletes a full stop and inserts) , `(dictate--insert "New line." s)`.  Then `(let ((last-command nil)) (undo))` → buffer `"Notes: The heart pumps blood to the lungs."`; `(let ((last-command 'undo)) (undo))` → `"Notes: The heart pumps."`; once more → `"Notes:"`.
- [ ] **Step 2: Run** → FAIL (undo takes everything, or a partial phrase).
- [ ] **Step 3: Implement**: in `dictate--insert`, when the marker's buffer is live, call `undo-boundary` in that buffer before and after the phrase's items are processed.
- [ ] **Step 4: Run** `make test` → pass.
- [ ] **Step 5: Docs** — README and manual: one sentence where "delete that" is described: "C-/ also takes back one phrase at a time."

### Task 4: Headings and list items

**Files:** Modify `dictate.el` (`dictate-commands` default; `dictate--parse-commands`; `dictate--insert`; session struct slot `heading`; new commands section functions); Test `test/dictate-test.el`.

**Interfaces:**
- Consumes: literal handling from Task 2 (text commands are protected the same way).
- Produces:
  - WHERE kind `text`: found anywhere in a phrase; the words before are typed first; ACTION is called with the rest of the phrase up to the next `text` command (string, possibly `""`), with point at the dictation point, in that buffer.  It returns non-nil when it did something; nil means the command's words and the rest are typed as ordinary text.  Parsed as `(text WORDS ACTION REST)`.  What it inserts (start to where it leaves point) is one entry in the session's history, so "delete that" removes it; the marker moves to point.
  - Default entries: `("new heading" dictate-new-heading text)`, `("new subheading" dictate-new-subheading text)`, `("new item" dictate-new-item text)`, `("new checkbox" dictate-new-checkbox text)`.
  - `(dictate-new-heading TEXT)`, `(dictate-new-subheading TEXT)`, `(dictate-new-item TEXT)`, `(dictate-new-checkbox TEXT)`: each returns nil unless `(derived-mode-p 'org-mode 'markdown-mode)`.  Heading: on a new line (a new line is started unless the current line is blank), `*`×level or `#`×level, a space, TEXT without trailing `.`, `,` or `;`, then `"\n"`; level = level of the nearest heading above (regexp `^\*+ ` / `^#+ `), 1 if none; subheading = that + 1.  With TEXT `""`: insert the prefix only and set the session's `heading` slot, so the next phrase is typed without its final `.` and followed by `"\n"`.  Item/checkbox: on a new line with the current line's indentation when the current line is an item, `- ` or `- [ ] `, TEXT without trailing `.`, `,` or `;`; no newline after.

- [ ] **Step 1: Failing tests** (Org via `(org-mode)` in a temp buffer; Markdown via `(if (fboundp 'markdown-mode) (markdown-mode) ...)` — define a throwaway `dictate-test-markdown-mode` derived from `text-mode` named `markdown-mode` only when `markdown-mode` is not `fboundp`, inside the test file)
  - `dictate-test-org-heading`: buffer `"* Visit\nSeen today."`, session at end, phrase `"New heading plan."` → `"* Visit\nSeen today.\n* Plan\n"`; then `"Follow up in two weeks."` → `"…\n* Plan\nFollow up in two weeks."`; then `"New subheading meds."` → adds `"\n** Meds\n"`.
  - `dictate-test-heading-alone`: Org `"* Visit\n"`, phrases `"New heading."` then `"Plan."` then `"Review labs."` → `"* Visit\n* Plan\nReview labs."`.
  - `dictate-test-heading-mid-phrase`: Org `"* A\n"`, phrase `"That is all, new heading plan."` → `"* A\nThat is all,\n* Plan\n"` (text before typed first; the trailing comma stays as dictated).
  - `dictate-test-org-items`: Org empty buffer: `"New item buy milk."` → `"- Buy milk"`; `"and eggs."` → `"- Buy milk and eggs."`; `"New item call mum, new checkbox pharmacy."` → adds `"\n- Call mum\n- [ ] Pharmacy"` (two `text` commands in one phrase).  Nested: buffer `"- A\n  - b"` at end, `"New item c."` → `"- A\n  - b\n  - C"`.
  - `dictate-test-markdown-heading`: `"# Notes\nText."` + `"New subheading plan."` → `"# Notes\nText.\n## Plan\n"`.
  - `dictate-test-heading-other-mode`: `text-mode` buffer, `"New heading plan."` → `"New heading plan."` typed as text.
  - `dictate-test-heading-read-only`: Org buffer, `buffer-read-only` t, `"New item buy milk."` → no error; kill ring top contains `"new item buy milk"` (case-insensitive) and buffer unchanged.
  - `dictate-test-heading-delete-that`: Org `"* A\n"`, `"New heading plan."` then `"Delete that."` → `"* A\n"`.
  - `dictate-test-literal-heading`: Org, `"A literal new item on the menu."` → `"A new item on the menu."`.
  - `dictate-test-text-commands-with-rest`: let-bind `dictate-commands` to `(append '(("add a task" ignore rest) ("kolon" ":" t)) (default-value 'dictate-commands))` — `(dictate--parse-commands "Add a task call pharmacy.")` is a `rest` item; `"x kolon y"` still splits on `":"`; `"New item x."` is a `text` item.
- [ ] **Step 2: Run** `make test` → new tests FAIL.
- [ ] **Step 3: Implement** parsing (`text` occurrences split the phrase; each `text` item's REST runs to the next `text` match or the end, trimmed), the runner (like function commands in `dictate--run-command`: `dictate--command-session` bound, point at marker; record `(START . END)` in history; read-only → `dictate--copy` of the words and rest as text), the four commands, and the `heading` slot handling in `dictate--insert-text`.
- [ ] **Step 4: Run** `make test` → pass; byte-compile silent.
- [ ] **Step 5: Docs** — `dictate-commands` docstring (`text` kind, with the "new item" example); header commentary; README "Voice commands" rows and a short "Headings and lists" subsection; manual: new section "Headings and lists" under Voice commands (menu entry + `@node`), `@findex` for the four commands, `@cindex headings`, `@cindex lists`.  `make info`.
- [ ] **Step 6: Verify** — `make test` (only the known flake may fail), byte-compile silent, `make info` clean.
