# dictate — notes for Claude

dictate.el is offline voice typing for Emacs: ffmpeg records the microphone,
Emacs cuts the sound into phrases at pauses, and `nemo-speech` (NeMo-Speech.cpp)
transcribes each phrase with the Orukeet model while the user keeps talking.
It also transcribes files (`dictate-transcribe-file`) and calls
(`dictate-meeting`, with speaker labels afterwards). One file, `dictate.el`.
Repo: github.com/n0w1ht/dictate, branch `main`.

The user is a physician and dictates clinical notes, sometimes with patient
details. **Keep audio private:** recordings go in a temporary folder only the
user can read (`dictate--audio-directory`), deleted when Emacs exits or once
used. Never add anything that sends audio or text off the machine, logs
transcripts, or keeps audio longer, unless asked.

## Commands

```sh
make test     # ERT, test/dictate-test.el (~35 s; the recording tests need ffmpeg)
make info     # rebuild doc/dictate.info and doc/dir from doc/dictate.texi
emacs -Q --batch -L . -f batch-byte-compile dictate.el; rm -f dictate.elc
```

- Byte-compiling gives no warnings; keep it that way (use `when-let*`,
  not the obsolete `when-let`). A variable you let-bind must be
  `defvar`ed *before* the binding, or the binding is lexical and does nothing.
- Local Emacs is 32.0.50; `Package-Requires` says 27.1. Don't use newer APIs
  without a fallback. There is no CI.
- The recording tests use a fake nemo-speech and a generated WAV. To run the
  real one: `DICTATE_TEST_NEMO`, `DICTATE_TEST_MODEL`, `DICTATE_TEST_WAV`.
- Before calling a change done: `make test` passes, no new compile warnings,
  and `make info` builds if the manual changed.

## How a phrase flows

```
ffmpeg (s16le, 16 kHz) → dictate--receive → dictate--frame (20 ms frames,
  loudness vs. a noise floor) → dictate--end-phrase after dictate-live-pause
  → dictate--enqueue (WAV, :gap, :language) → dictate--next (one nemo-speech
  at a time) → dictate--type-phrase → dictate--insert
dictate--insert: dictate--process-text (corrections, then
  dictate-text-functions) → dictate--parse-commands → for each item:
  string   → dictate--insert-text (dictate--join, dictate--fit, dictate--put)
  command  → dictate--run-command (string typed, or function called at the marker)
  rest     → dictate--run-rest-command (function called with the rest of the phrase)
```

- State is a `dictate--session` struct. `marker` is where text goes; it is
  separate from point so the user can type elsewhere meanwhile. `history`
  holds (START . END) markers for "delete that"; `period` the position of a
  full stop the model wrote, which `dictate--join` may take back.
- `dictate--put` is the only place that inserts dictated text. Point follows
  only when it was at the marker.
- Read-only buffer: text goes to the kill ring instead (`dictate--copy`).
- Meeting sessions skip command parsing entirely, and their marker must not
  move: the labelled transcript replaces the text from `start` to the marker.
- A function command runs with point at the marker, and the marker is then
  set to where it left point. A command that moves the marker itself (like
  `dictate-mark-here`) must set `dictate--marker-moved`.
- `rest` commands run in the selected window's buffer, not at the marker,
  and their errors are caught so dictation goes on.
- `dictate-desktop` types in other programs: the session's marker is in
  the hidden buffer ` *dictate-desktop*`, and after each phrase
  `dictate--desktop-sync` sends the IBus engine (`ibus/dictate-ibus.py`,
  D-Bus `io.github.n0w1ht.Dictate`) backspaces plus new text, by diffing
  that buffer against what was sent. `dictate--desktop-check` starts the
  buffer afresh when the engine's key/focus serial changed. Tests fake
  the engine through `dictate--desktop-call`.  The engine's `TypePassword`
  is for password-store-login.el (another repo): it types only into
  password and PIN fields.
- `dictate--transcribe` sends the phrase to the speech server
  (`;;;; Speech server`, `nemo-speech serve` on 127.0.0.1 with a key in a
  0600 file, via curl) when `dictate--server-ready-p`, else runs
  `dictate--transcribe-alone` (one nemo-speech per phrase) and asks the
  server to start. Any server failure falls back to the alone path for
  that phrase and backs off until the next `dictate--start`. Meeting
  speaker labels and file transcription always use the CLI. The test
  file sets `dictate-server` nil; server tests use
  `dictate-test--with-server` and `test/fake-server.py`.
- Corrections run before command parsing, so a correction can map a misheard
  command to the command's words (`("kama" . "comma")`).

## Tests

- `test/dictate-test.el`. `dictate-test--session` makes a session at a
  position; `dictate--insert` on it simulates a transcribed phrase. Use that
  for anything about text, commands or spacing; no audio needed.
- The test file sets `dictate-command-feedback`, `dictate-dictionary` and
  `dictate-corrections-file` so tests play no sound and never touch the
  user's real aspell dictionary or `~/.emacs.d/dictate/corrections.eld`.
  Keep it that way: new options that touch the user's files or devices get
  a safe default in that block.
- Tests needing external tools use `skip-unless` (aspell).
- `ert` runs each test in a temp buffer, which is not the selected window's
  buffer. Compare against `(window-buffer (selected-window))` where that
  matters.
- Every behaviour change or bug fix gets a test.

## Docs: update them with the code

A user-visible change touches all of these together:
1. The docstrings, and the command list in the file's header commentary.
2. `README.md`: the sections, the voice-command table and the settings table.
3. `doc/dictate.texi`, the manual (`C-h R dictate`): the chapter, the settings
   chapter, and index entries (`@cindex`, `@findex`, `@vindex`, `@kindex`).
   Run `make info` and commit the regenerated `doc/dictate.info` and `doc/dir`.

## Style

- Prose (docstrings, README, manual, messages, commit messages): plain short
  English, second person, about what the user hears, sees and says. "The text
  goes where the cursor was", not "inserts at the session marker". Echo-area
  messages start with "Dictate: ".
- Commit subjects are plain sentence fragments about the user-facing change
  ("Switch to Orukeet on NeMo-Speech; add corrections, replay,
  retranscribe"); the body says what was wrong and what happens now, and
  lists renamed options.
- Elisp: `lexical-binding`, `cl-lib`/`subr-x`/`seq`, checkdoc-clean docstrings
  (two spaces after a period, arguments in CAPS), sections marked `;;;;`.
  Internal symbols are `dictate--`. Match the comment density around you.

## The user's setup

- Configured in `~/.emacs.d/lisp/my-init-tools.el` (a different git repo,
  `~/.emacs.d`): `C-c v` toggle, `C-c V` `dictate-mark-here`, languages
  en and hu, and in `:config` their own `dictate-commands`: "comma" anywhere,
  "kolon" → ":" anywhere, "add a task" (`my/dictate-task`, org-capture into
  their inbox). Tests use the default commands, not these.
- Their learnt corrections are in `~/.emacs.d/dictate/corrections.eld`. Don't
  edit it unless asked.
- nemo-speech is under `~/.nemo-speech/` (Vulkan build, AMD iGPU); the model is
  `orukeet-v0.1.0-f16.gguf`.
- Work happens on `main` locally, and on `claude/*` branches with PRs from
  cloud sessions. Commit or push only when the user asks; check `git status`
  first, as there is often uncommitted work.
