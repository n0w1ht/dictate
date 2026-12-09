# Speech Server Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Transcribe dictated phrases through a `nemo-speech serve` process that dictate starts and stops, so the model stays loaded (≈0.2 s per phrase instead of 0.7–1.0 s).

**Architecture:** A new `;;;; Speech server` section in `dictate.el` owns one server process (start, readiness poll, idle stop, restart on config change, back-off after failure).  `dictate--transcribe` keeps its contract `(WAV CALLBACK)` and dispatches: server ready → async `curl` POST; otherwise the existing CLI run, and it asks the server to start for next time.  Any server failure for a phrase falls back to the CLI for that phrase.

**Tech Stack:** Emacs Lisp (27.1+), `make-process`, curl, `json-encode`; tests: ERT with a fake `nemo-speech` whose `serve` is a small python3 HTTP server.

**Spec:** `docs/superpowers/specs/2026-12-09-speech-server-design.md`

## Global Constraints

- `Package-Requires: ((emacs "27.1"))`: no newer APIs without fallback.  `json-encode` (json.el) is fine.
- Byte-compile with zero warnings: `emacs -Q --batch -L . -f batch-byte-compile dictate.el; rm -f dictate.elc`.  `when-let*`, not `when-let`.  `defvar` before any dynamic let-binding.
- Internal symbols `dictate--`; echo-area messages start with `"Dictate: "`; docstrings checkdoc-clean, plain second-person prose (see CLAUDE.md "Style").
- Privacy: server binds `127.0.0.1` only; API key is random per Emacs, **never on any command line** (server reads it from a 0600 YAML file in `(dictate--audio-directory)`; curl reads the header from stdin with `-K -`).  No transcript or audio is logged; the server runs without `--access-log`.
- Server flags (verified on nemo-speech 0.3.0): `serve --host 127.0.0.1 --port P --asr-model MODEL --no-ui --config FILE` (+ `--device D` when `dictate-device`).  Config file content: `http:\n  api-key: KEY\n`.  `/health` answers 200 without a key; transcription without key → 401.
- Request (verified): `POST http://127.0.0.1:P/v1/audio/transcriptions`, multipart: `file=@WAV`, `response_format=text`, `language=CODE` when `dictate-language`, `automatic_punctuation=false` when `dictate-punctuation` is `spoken`, `speech_contexts=[{"phrases":[...]}]` from `(dictate--vocabulary)` when non-empty.  Use `--form-string` for every non-file field (values may start with `@` or `<`).
- Defaults: `dictate-server` t, `dictate-server-port` 18179 (8080 is llama-swap), `dictate-server-idle-minutes` 30 (nil = until Emacs exits).
- Unchanged: meeting speaker labels and `dictate-transcribe-file` keep using `dictate--run` with the CLI.
- Leave existing uncommitted changes in the repo alone (when-let* and the D-Bus timeout); they are the user's work in progress.  Commit only when the user asks.

## Review Focus

1. **Port taken by another program** (e.g. a stray server on 18179): `/health` may answer 200 from it.  Ready must also require our process alive and our first authenticated request to succeed; a 401/other failure falls back to the CLI and marks the server failed.  → test in Task 2 (`dictate-test-server-foreign-port`).
2. **Server dies mid-dictation** (GPU reset, OOM): the in-flight phrase is still typed (CLI fallback), later phrases go to the CLI, nothing is lost or reordered.  → Task 2 (`dictate-test-server-dies`).
3. **Model, device or port changed while running**: the next phrase must not use the old server; it restarts.  → Task 1 (`dictate-test-server-restart-on-change`).
4. **Vocabulary with quotes, commas or a leading `@`** ("Dr. O'Brien", "@home"): sent verbatim as JSON, curl does not read a file.  → Task 2 (`dictate-test-server-request-fields`).
5. **Cancel while a request is in flight**: nothing typed, WAV deleted, `dictate--jobs` back to 0 (existing `dictate--next` handles it if the callback contract holds).  → Task 2 (`dictate-test-server-cancel`).

---

### Task 1: Server lifecycle

**Files:**
- Modify: `dictate.el` — options under `;;;;; Speech recognition`; new section `;;;; Speech server` after `;;;; Transcribing`'s `dictate--tail` / before `;;;; Corrections`; `kill-emacs-hook`.
- Test: `test/dictate-test.el` (new fake server helper + tests, near `dictate-test--fake-nemo`).

**Interfaces:**
- Produces:
  - `defcustom dictate-server` (boolean, t), `dictate-server-port` (integer, 18179), `dictate-server-idle-minutes` (choice nil / number, 30).
  - `(dictate--server-ensure)` → nil.  Non-blocking.  Starts the server unless `dictate-server` is nil, it is already running with the current config, or it failed since the last `(dictate--server-reset-failure)`.  Restarts it when the config differs.
  - `(dictate--server-ready-p)` → non-nil when process alive, config equals current, and `/health` has answered 200.
  - `(dictate--server-url PATH)` → `"http://127.0.0.1:PORT" PATH`.
  - `(dictate--server-key)` → the key string (generated once per Emacs, 32 hex chars from `random`/`secure-hash`).
  - `(dictate--server-fail REASON)` → stops the server, sets the failure flag, `message`s `"Dictate: speech server unavailable (REASON); transcribing without it"` once.
  - `(dictate--server-reset-failure)` → clears the flag (called from `dictate--start`).
  - `(dictate--server-touch)` → restarts the idle timer.
  - `(dictate-server-stop)` interactive, autoloaded → stops server and timers.
  - `(dictate--server-state)` → one of `off`, `starting`, `ready`, `failed`, `disabled` (for `dictate-check` in Task 3).
- Config key: `(list program model dictate-device dictate-server-port)`.

- [ ] **Step 1: Write the fake server helper and failing tests**

  `dictate-test--fake-nemo-server (dir &optional text status)`: writes `DIR/nemo-speech`, a sh script that for `transcribe` behaves like `dictate-test--fake-nemo` and for `serve` `exec`s `python3 DIR/server.py "$@"`.  `server.py` parses `--port` and `--config` (reads `api-key:`), serves `GET /health` → 200, `POST /v1/audio/transcriptions` → checks bearer (401 if wrong), appends the raw multipart field names and values (not the file bytes) as one JSON line to `DIR/requests`, answers TEXT with STATUS (default 200).  Writes its argv to `DIR/serve-args`.  Tests using it `skip-unless` python3 and curl.

  Tests:
  - `dictate-test-server-starts-and-stops`: `(dictate--server-ensure)` → `(dictate-test--wait #'dictate--server-ready-p 10)`; `serve-args` contains `"--host 127.0.0.1"` and `"--port 18179"`-style port (use a test port, e.g. `(+ 20000 (random 10000))`), **does not contain the key**; config file mode is `#o600`; `(dictate-server-stop)` → process gone, `(dictate--server-state)` is `off`, config file deleted.
  - `dictate-test-server-disabled`: `dictate-server` nil → `dictate--server-ensure` starts nothing, state `disabled`.
  - `dictate-test-server-restart-on-change`: ready, then let-bind a different `dictate-model` file → `dictate--server-ready-p` nil immediately; `dictate--server-ensure` → ready again with new `--asr-model` in `serve-args`.
  - `dictate-test-server-start-failure`: fake `serve` exits 2 at once → state `failed`; a second `dictate--server-ensure` does not start another process (count `serve-args` writes); after `dictate--server-reset-failure` it tries again.
  - `dictate-test-server-idle-stop`: `dictate-server-idle-minutes` 0.02 → server stops within 5 s of `dictate--server-touch`.

- [ ] **Step 2: Run, expect failures**

  Run: `make test` — the new tests FAIL (void-function `dictate--server-ensure`); others pass.

- [ ] **Step 3: Implement the lifecycle in `dictate.el`**

  Server process: `make-process` with `:noquery t`, stdout/stderr to buffer ` *dictate-server*` (kept for `dictate--tail` in failure messages), sentinel → if not stopped on purpose, `dictate--server-fail` with the tail.  Readiness: poll `/health` with async `curl -s -o /dev/null -w %{http_code}` every 0.3 s, give up after 30 s → fail.  Config file written inside `(with-file-modes #o600 ...)` (Emacs 25.1+) in `(dictate--audio-directory)`, deleted on stop.  Add `dictate-server-stop` to `kill-emacs-hook`.

- [ ] **Step 4: Run, expect pass; byte-compile clean**

  Run: `make test` → all pass.  Run the byte-compile command → no output.

### Task 2: Transcribe through the server, with fallback

**Files:**
- Modify: `dictate.el` — `dictate--transcribe` (≈ line 1103), new `dictate--server-arguments`, `dictate--server-transcribe`; call `(dictate--server-reset-failure)` and `(dictate--server-ensure)` at the top of `dictate--start` (warms the server while you start talking).
- Test: `test/dictate-test.el`.

**Interfaces:**
- Consumes: everything Task 1 produces; `dictate--vocabulary`, `dictate--clean`, `dictate--jobs`, `dictate--update-mode-line`.
- Produces:
  - `(dictate--server-arguments WAV)` → list of curl args (no key; key goes in on stdin), e.g. `("-sS" "-K" "-" "-w" "\n%{http_code}" "-F" "file=@WAV" "--form-string" "response_format=text" ...  URL)`.
  - `(dictate--server-transcribe WAV CALLBACK)`: CALLBACK gets the cleaned text, or the symbol `fallback` on any curl/HTTP failure (non-zero exit, status ≠ 200).
  - `dictate--transcribe` unchanged signature/contract: callback gets text or nil.  Order: if `(dictate--server-ready-p)` → server; on `fallback` → `dictate--server-fail` and run the CLI for the same WAV.  Else → `(dictate--server-ensure)` and the CLI.  `dictate--jobs` counts each phrase once, whichever path.  Each successful server reply calls `dictate--server-touch`.

- [ ] **Step 1: Write failing tests** (all with the Task 1 fake, a test port, `skip-unless` python3/curl)

  - `dictate-test-server-transcribe`: server ready; `(dictate--transcribe wav cb)` → result `"So I said hello to Dr. Müller."` (UTF-8 intact); `DIR/calls` (CLI log) absent; `requests` has one line; `dictate--jobs` 0 after.
  - `dictate-test-server-request-fields`: `dictate-language` "hu", `dictate-punctuation` `spoken`, `dictate-vocabulary` `("Dr. O'Brien" "@home" "a, b")` → request has `language=hu`, `automatic_punctuation=false`, `response_format=text`, and `speech_contexts` parses as JSON to `[{"phrases":["Dr. O'Brien","@home","a, b"]}]`.  With `dictate-language` nil and punctuation `model`, neither `language` nor `automatic_punctuation` is sent.  `(process-command)` of the curl process never contains the key (capture via `advice-add` on `make-process` in the test, removed in `unwind-protect`).
  - `dictate-test-server-foreign-port`: fake server answers 401 to every POST (wrong key) → result still the CLI's text, state `failed`, next phrase goes straight to the CLI (no new request line).
  - `dictate-test-server-dies`: ready, then kill the server process; `dictate--transcribe` → CLI text returned, no error signalled.
  - `dictate-test-server-cancel`: live session via `dictate-test--with-setup` + server; `dictate-cancel` while a request is in flight (fake server `sleep 1` before answering) → buffer unchanged, `dictate--jobs` 0, no WAV left in `(dictate--audio-directory)` from that phrase.
  - `dictate-test-server-not-ready-uses-cli`: server still starting (fake `serve` sleeps 2 s before listening) → first phrase transcribed by the CLI, and a phrase after readiness goes to the server.
  - Existing `dictate-test-record-stop-insert` and `dictate-test-live-phrases` still pass unchanged (they use `dictate-test--fake-nemo`, whose `serve` exits 2 → CLI path).  Set `dictate-server` nil in the `dictate-test--with-setup` let-list only if they become flaky; prefer they exercise the fallback.

- [ ] **Step 2: Run, expect failures**

  Run: `make test` — new tests FAIL.

- [ ] **Step 3: Implement**

  curl process: `make-process` `:coding 'utf-8`, `:connection-type 'pipe`, `:noquery t`; send `header = "Authorization: Bearer KEY"\n` then `process-send-eof`.  Split the `-w "\n%{http_code}"` trailer off the output.  Find curl with `executable-find "curl"`; missing curl → treat as not ready (CLI), state `failed` with reason "curl not found".

- [ ] **Step 4: Run, expect pass; byte-compile clean**

  Run: `make test` and the byte-compile command.

- [ ] **Step 5: Measure on the real model**

  Run: `DICTATE_TEST_NEMO=$(ls ~/.nemo-speech/*/bin/nemo-speech) DICTATE_TEST_MODEL=~/.nemo-speech/models/orukeet-v0.1.0-f16.gguf make test` → pass; then in a batch Emacs, time ten `dictate--transcribe` calls on a 2 s espeak WAV: expect ≈0.2–0.3 s each after the first.

### Task 3: `dictate-check` and docs

**Files:**
- Modify: `dictate.el` (`dictate-check` ≈ line 2198; header commentary lines 9–62), `README.md` (`## Use` new `### Speed: the speech server` or a line in Install; `## Settings` table; `## If something goes wrong`), `doc/dictate.texi` (Installing chapter section "The speech server"; settings chapter; `@vindex dictate-server`, `@vindex dictate-server-port`, `@vindex dictate-server-idle-minutes`, `@findex dictate-server-stop`, `@cindex speech server`), regenerate `doc/dictate.info` and `doc/dir`.
- Test: `test/dictate-test.el`.

**Interfaces:**
- Consumes: `dictate--server-state`, `dictate--server-url`.

- [ ] **Step 1: Failing test** `dictate-test-check-server`: with `dictate-server` nil, `*dictate-check*` contains `"speech server: off (dictate-server is nil)"`; with a ready fake server, it contains `"speech server: running on 127.0.0.1:PORT"`; with state `failed`, `"--"` prefix and the reason.
- [ ] **Step 2: Run, expect fail** — `make test`.
- [ ] **Step 3: Implement the `dictate-check` line** (states: `ready` → `OK  speech server: running on 127.0.0.1:P`; `starting`; `off` → `OK  speech server: starts when you dictate`; `failed` → `--  speech server: REASON; phrases use nemo-speech one at a time`; `disabled`).
- [ ] **Step 4: Docs** — header commentary adds `M-x dictate-server-stop  free the memory the model holds`; README and manual explain in plain words: dictate keeps the model loaded in a helper so each phrase comes about a second sooner; it listens only on this computer; it stops after 30 idle minutes; how to turn it off.  `make info`.
- [ ] **Step 5: Verify** — `make test` passes, byte-compile silent, `make info` builds without warnings.
