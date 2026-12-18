# Timed Words, Speakers and a Corrections Switch Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Other packages can get timed words and speakers from dictate.el, with a language and corrections chosen per call; the user can turn all clean-up off and on.

**Architecture:** One predicate, `dictate--clean-up-p`, gates corrections, fillers and vocabulary everywhere.  `dictate-transcribe-words` and `dictate-speakers` reuse the ffmpeg → nemo-speech CLI path of `dictate-transcribe-file` (`dictate--run`), with temporary files in `dictate--audio-directory`.  Corrections on timed words are a pure function over a word list.

**Tech Stack:** Emacs Lisp (27.1+), ERT, nemo-speech 0.3.0 CLI, ffmpeg.

**Spec:** `docs/superpowers/specs/2026-12-18-timed-words-design.md`

## Global Constraints

- One file, `dictate.el`; Emacs 27.1 APIs only (no `keymap-*`, no `string-search` without fallback); `when-let*` not `when-let`; byte-compiles with no warnings: `emacs -Q --batch -L . -f batch-byte-compile dictate.el; rm -f dictate.elc`.
- `make test` passes; every behaviour has a test in `test/dictate-test.el`.  New options touching user files get a safe default in the test file's top `setq` block.
- Temporary audio and output only in `(dictate--audio-directory)`, deleted when the call ends, success or failure.  Nothing sent off the machine.
- Per-call values are let-bound, never `setq` on user options.
- Docs with each user-visible change: docstrings and header command list; README sections and settings table; `doc/dictate.texi` chapter, settings chapter, `@cindex`/`@findex`/`@vindex`/`@kindex`; `make info`, commit `doc/dictate.info` and `doc/dir`.
- Prose: plain, second person; messages start "Dictate: ".  Commit subjects are user-facing sentence fragments.
- Word plists: `(:word STRING :start SECONDS :end SECONDS)` plus `:speaker INTEGER` when known.  Turn plists: `(:start S :end S :speaker N)`.

## Review Focus

1. A call that fails (ffmpeg can't read FILE, nemo-speech exits non-zero): CALLBACK gets `(:error …)` once, and no WAV or JSON is left in the private folder.  Test in Task 4.
2. Settings changed between the call and the callback (user toggles corrections or switches language while a long file runs): the call uses the values from when it started.  Test in Task 4.
3. A correction matching a word with punctuation and a capital ("Troponine," → "Troponin,"): punctuation and capital kept.  Test in Task 3.
4. A correction to "," at the very first word, and a filler with a comma ("Um, the"): no empty words, no leading comma, next word capitalised.  Tests in Task 3.
5. Speakers asked for but diarization fails: words still come, with `:speakers-error`.  Test in Task 4.

---

### Task 1: The corrections switch

**Files:**
- Modify: `dictate.el` — new defcustom near `dictate-corrections` (~line 387); `dictate--vocabulary` (1019); `dictate--process-text` (1635); `dictate--correct-transcript` (2583); `dictate-correct` (2514); header command list
- Test: `test/dictate-test.el`
- Docs: `README.md`, `doc/dictate.texi`, `doc/dictate.info`, `doc/dir`

**Interfaces:**
- Produces: `dictate-use-corrections` (defcustom, boolean, default `t`); `(dictate--clean-up-p) -> boolean` (returns `dictate-use-corrections`; the only place that reads it); `dictate-toggle-corrections` (interactive command).

- [ ] **Step 1: Write the failing tests**

```elisp
(ert-deftest dictate-test-corrections-off-keeps-everything ()
  (let ((dictate-use-corrections nil)
        (dictate-filler-words '("um"))
        (dictate-corrections '(("troponine" . "troponin")))
        (dictate-text-functions nil))
    (should (equal (dictate--process-text "Um, the troponine is up.")
                   "Um, the troponine is up."))))

(ert-deftest dictate-test-corrections-off-no-vocabulary ()
  (let ((dictate-use-corrections nil)
        (dictate-vocabulary '("troponin"))
        (dictate-corrections '(("troponine" . "troponin"))))
    (should-not (dictate--vocabulary))))

(ert-deftest dictate-test-corrections-on-unchanged ()
  (let ((dictate-use-corrections t)
        (dictate-filler-words '("um"))
        (dictate-corrections '(("troponine" . "troponin")))
        (dictate-text-functions nil))
    (should (equal (dictate--process-text "Um, the troponine is up.")
                   "The troponin is up."))))

(ert-deftest dictate-test-toggle-corrections ()
  (let ((dictate-use-corrections t) said)
    (cl-letf (((symbol-function 'message)
               (lambda (fmt &rest args) (setq said (apply #'format fmt args)))))
      (dictate-toggle-corrections)
      (should-not dictate-use-corrections)
      (should (equal said "Dictate: corrections off"))
      (dictate-toggle-corrections)
      (should (equal said "Dictate: corrections on")))))
```

Also extend `dictate-test-transcribe-file`'s pattern in a new test `dictate-test-transcribe-file-corrections-off`: same fake nemo-speech, `dictate-use-corrections nil`; the srt still says "troponine".

- [ ] **Step 2: Run** `make test` — expect the four new off-tests to FAIL (`void-variable dictate-use-corrections` / `void-function`); `dictate-test-corrections-on-unchanged` passes (guard).

- [ ] **Step 3: Implement.**  `dictate--vocabulary` returns nil unless `(dictate--clean-up-p)`.  `dictate--process-text` skips `dictate--remove-fillers` and `dictate--apply-corrections` unless it, but still runs `dictate-text-functions`.  `dictate--correct-transcript` does nothing unless it.  `dictate-toggle-corrections` sets the variable for the session (`setq`, this is the user's own command) and messages.  `dictate-correct` still learns; when corrections are off its message ends "; corrections are off".  Mode line: no change.

- [ ] **Step 4: Run** `make test` and byte-compile — PASS, no warnings.

- [ ] **Step 5: Docs** — README settings table row for `dictate-use-corrections`, the command in the commands list; texi: a paragraph in the corrections chapter, `@vindex dictate-use-corrections`, `@findex dictate-toggle-corrections`; `make info`.

- [ ] **Step 6: Commit** — `git commit -m "A switch for corrections, fillers and vocabulary"`.

### Task 2: Language for files; meetings keep theirs; a diarization model

**Files:**
- Modify: `dictate.el` — `dictate-transcribe-file` (2626), `dictate--label-speakers` (1105), session struct (add `language`), session creation (~756), new defcustom near `dictate-file-speakers` (211); the two `"--diarize"` sites (1137, 2668)
- Test: `test/dictate-test.el`; docs as in Task 1

**Interfaces:**
- Produces: `dictate-diarization-model` (defcustom, `nil` or file/repo string); `(dictate--diarize-arguments) -> list` (`("--diarize")` plus `("--diar-model" M)` when set); `dictate-transcribe-file (file &optional format output language)`; `dictate--session-language`.

- [ ] **Step 1: Write the failing tests**
  - `dictate-test-transcribe-file-language`: as `dictate-test-transcribe-file`, call `(dictate-transcribe-file video "srt" nil "hu")` with `dictate-language "en"`; the logged args contain `--language hu`; `dictate-language` is still `"en"` afterwards.
  - `dictate-test-transcribe-file-asks-language`: with `dictate-languages '("en" "hu")`, `completing-read` stubbed to return `"hu"`, `call-interactively` on `dictate-transcribe-file` (stub `read-file-name` too) passes `--language hu`.  With `dictate-languages '("en")` it does not ask (stub signals if called).
  - `dictate-test-diarize-arguments`: `(let ((dictate-diarization-model nil)) (dictate--diarize-arguments))` ⇒ `("--diarize")`; with `"m.gguf"` ⇒ `("--diarize" "--diar-model" "m.gguf")`.
  - `dictate-test-meeting-speakers-language`: extend the pattern of `dictate-test-meeting-speakers` (test file ~line 1560): start the meeting with `dictate-language "hu"`, set it to `"en"` before stopping; the `--diarize` call's args contain `--language hu`.

- [ ] **Step 2: Run** `make test` — expect FAIL on all four.

- [ ] **Step 3: Implement.**  Interactive spec asks via `dictate--read-language` with the current language as default when `(cdr dictate-languages)`; LANGUAGE `nil` from Lisp means `dictate-language`; the run let-binds `dictate-language`.  Session gets `language` set at creation; `dictate--label-speakers` let-binds `dictate-language` to it.  Both `--diarize` sites use `dictate--diarize-arguments`.

- [ ] **Step 4: Run** `make test`, byte-compile — PASS.

- [ ] **Step 5: Docs** — the file-transcription chapter (language prompt), settings table and `@vindex dictate-diarization-model`; `make info`.

- [ ] **Step 6: Commit** — `git commit -m "Choose the language of a file transcript; meetings label speakers in their own language"`.

### Task 3: Corrections on timed words

**Files:**
- Modify: `dictate.el` — new section `;;;; Timed words` before `;;;; Typing in other programs`
- Test: `test/dictate-test.el`

**Interfaces:**
- Consumes: `dictate--correction-regexp`, `dictate--match-case`, `dictate--learned-corrections`, `dictate-filler-words`.
- Produces: `(dictate--clean-words WORDS) -> WORDS` — fillers then corrections, in that order, on a list of word plists; returns a new list, never modifies its argument.  `(dictate--spread TEXTS START END) -> list of (START . END)` — times shared in proportion to `(max 1 (length text))`.

- [ ] **Step 1: Write the failing tests** (helper `dictate-test--w (word start end &optional speaker)` builds a plist):

```elisp
(ert-deftest dictate-test-clean-words-one-for-one ()
  (let ((dictate-corrections '(("troponine" . "troponin"))) (dictate-filler-words nil))
    (should (equal (dictate--clean-words (list (dictate-test--w "Troponine," 1.0 1.5 2)))
                   (list (dictate-test--w "Troponin," 1.0 1.5 2))))))

(ert-deftest dictate-test-clean-words-two-into-one ()
  (let ((dictate-corrections '(("pulmo nary" . "pulmonary"))) (dictate-filler-words nil))
    (should (equal (dictate--clean-words (list (dictate-test--w "pulmo" 0.0 0.4)
                                               (dictate-test--w "nary." 0.4 0.9)))
                   (list (dictate-test--w "pulmonary." 0.0 0.9))))))

(ert-deftest dictate-test-clean-words-one-into-two ()
  (let ((dictate-corrections '(("multis" . "múlt is"))) (dictate-filler-words nil))
    (let ((out (dictate--clean-words (list (dictate-test--w "multis" 0.0 1.1 1)))))
      (should (equal (mapcar (lambda (w) (plist-get w :word)) out) '("múlt" "is")))
      (should (= (plist-get (car out) :start) 0.0))
      (should (= (plist-get (cadr out) :end) 1.1))
      (should (equal (mapcar (lambda (w) (plist-get w :speaker)) out) '(1 1))))))

(ert-deftest dictate-test-clean-words-to-nothing ()
  (let ((dictate-corrections '(("erm" . ""))) (dictate-filler-words nil))
    (should (equal (mapcar (lambda (w) (plist-get w :word))
                           (dictate--clean-words (list (dictate-test--w "a" 0 1)
                                                       (dictate-test--w "erm" 1 2)
                                                       (dictate-test--w "b" 2 3))))
                   '("a" "b")))))

(ert-deftest dictate-test-clean-words-to-comma ()
  (let ((dictate-corrections '(("kama" . ","))) (dictate-filler-words nil))
    (should (equal (dictate--clean-words (list (dictate-test--w "yes" 0 1)
                                               (dictate-test--w "kama" 1 2)
                                               (dictate-test--w "no" 2 3)))
                   (list (dictate-test--w "yes," 0 1) (dictate-test--w "no" 2 3))))
    (should (equal (mapcar (lambda (w) (plist-get w :word))
                           (dictate--clean-words (list (dictate-test--w "kama" 0 1)
                                                       (dictate-test--w "no" 1 2))))
                   '("no")))))

(ert-deftest dictate-test-clean-words-filler ()
  (let ((dictate-corrections nil) (dictate-filler-words '("um")))
    (should (equal (mapcar (lambda (w) (plist-get w :word))
                           (dictate--clean-words (list (dictate-test--w "Um," 0 1)
                                                       (dictate-test--w "the" 1 2)
                                                       (dictate-test--w "end." 2 3))))
                   '("The" "end.")))))

(ert-deftest dictate-test-clean-words-command-word ()
  "A correction to a spoken command is written as words."
  (let ((dictate-corrections '(("neoline" . "new line"))) (dictate-filler-words nil))
    (should (equal (mapcar (lambda (w) (plist-get w :word))
                           (dictate--clean-words (list (dictate-test--w "Neoline" 0 1))))
                   '("New" "line")))))

(ert-deftest dictate-test-clean-words-leaves-argument ()
  (let* ((dictate-corrections '(("a" . "b"))) (dictate-filler-words nil)
         (words (list (dictate-test--w "a" 0 1))))
    (dictate--clean-words words)
    (should (equal words (list (dictate-test--w "a" 0 1))))))
```

- [ ] **Step 2: Run** `make test` — FAIL (`void-function dictate--clean-words`).

- [ ] **Step 3: Implement** `dictate--clean-words` and `dictate--spread`.  The approach (not determined by the tests): join the words' text with single spaces, keeping each word's character span; for each correction (`dictate-corrections`, then learnt), search with `dictate--correction-regexp`, `case-fold-search` t; the run is the words whose spans the match touches; the run's new text is the first word's text before the match + `(dictate--match-case found meant)` + the last word's text after the match; split on whitespace; empty ⇒ drop the run; text that is only punctuation ⇒ append to the word before the run (dropped at the start); otherwise words with `dictate--spread` over the run's first start to last end, speaker of the run's first word.  Rebuild and continue searching after the replacement.  Fillers: a word whose text, down-cased without punctuation, is in `dictate-filler-words` is dropped; when it had a capital, the next word gets one.

- [ ] **Step 4: Run** `make test`, byte-compile — PASS.

- [ ] **Step 5: Commit** — `git commit -m "Corrections and fillers on timed words"`.

### Task 4: `dictate-transcribe-words`

**Files:**
- Modify: `dictate.el` (the `;;;; Timed words` section; header command list)
- Test: `test/dictate-test.el`; docs (new manual chapter "For other packages", README section)

**Interfaces:**
- Consumes: `dictate--clean-up-p`, `dictate--clean-words`, `dictate--diarize-arguments`, `dictate--vocabulary`, `dictate--run`, `dictate--audio-directory`, `dictate--program`, `dictate--model`, `dictate--ffmpeg`, `dictate--jobs`.
- Produces: `(dictate-transcribe-words FILE CALLBACK &rest OPTIONS)`, autoloaded, OPTIONS `:language` (string, `auto`, or omitted), `:speakers`, `:corrections` (`t`/`nil`/omitted).  CALLBACK gets `(:words WORDS :duration S)`, plus `:speakers-error MSG` when diarization failed; or `(:error MSG)`.  Signals `user-error` at once when FILE isn't readable.  Also `(dictate--to-wav FILE CALLBACK)` → calls CALLBACK with `(wav . nil)` or `(nil . failure)`, used by Task 5.

- [ ] **Step 1: Write the failing tests** with a fake nemo-speech (like `dictate-test-transcribe-file`) that logs `$*` to `args` and, after `-o`, writes `{"words": [{"word": "Jó", "start": 0, "end": 0.3, "confidence": 1, "speaker": 1}, {"word": "troponine.", "start": 0.4, "end": 0.9, "confidence": 1, "speaker": 2}], "duration": 1.0}`; when `DIARIZE_FAILS` exists in the test dir and `--diarize` is in `$*`, exit 1.  A macro `dictate-test--with-words` sets up dir, program, model, `dictate-test--wav`, and waits with `dictate-test--wait` for the callback.
  - `dictate-test-words`: `:speakers t :corrections nil :language "hu"` ⇒ `:words` equal to the two words with `:speaker`, no `:confidence`; `:duration` 1.0; args contain `--word-times`, `--diarize`, `--language hu`, no `--speech-context`.
  - `dictate-test-words-corrections`: `dictate-corrections '(("troponine" . "troponin"))`, `:corrections t` ⇒ second word "troponin."; with `dictate-vocabulary '("x")`, args contain `--speech-context x`.
  - `dictate-test-words-auto-language`: `:language 'auto` ⇒ no `--language` in args.
  - `dictate-test-words-captures-settings` (Review Focus 2): call with `dictate-use-corrections t` and `dictate-language "hu"`, then before the callback runs set both to other values (`nil`, `"en"`) with `setq` inside the test's `let`; result still corrected, args have `--language hu`.
  - `dictate-test-words-speakers-fail` (Review Focus 5): with `DIARIZE_FAILS`, result has `:words` without `:speaker` and a string `:speakers-error`.
  - `dictate-test-words-failure-cleans-up` (Review Focus 1): fake exits 1 always ⇒ callback once with `(:error …)`; and with an unreadable-by-ffmpeg file (a text file named `x.wav`) ⇒ `(:error …)`; in both, `(directory-files (dictate--audio-directory) nil "\\.\\(wav\\|json\\)\\'")` has no new entries.
  - `dictate-test-words-missing-file`: `(should-error (dictate-transcribe-words "/nonexistent.wav" #'ignore) :type 'user-error)`.

- [ ] **Step 2: Run** `make test` — FAIL (`void-function`).

- [ ] **Step 3: Implement.**  Resolve options to values at call time (language, clean-up, vocabulary).  `dictate--to-wav` (factored out of `dictate-transcribe-file`, which then uses it) makes the WAV with `make-temp-file` inside `(dictate--audio-directory)`.  Arguments: `transcribe WAV --model M --no-warmup --word-times -f json --force -o OUT`, plus `--language`, `--device`, `--speech-context` phrases, `dictate-extra-args`, and `dictate--diarize-arguments` when `:speakers`.  Parse OUT with `json-read` (alist, Emacs 27); keep word, start, end, speaker.  Apply `dictate--clean-words` when clean-up is on.  Delete WAV and OUT in every path, then call CALLBACK exactly once; errors in parsing become `(:error …)`.  `dictate--jobs` up while running, `dictate--update-mode-line` after.

- [ ] **Step 4: Run** `make test`, byte-compile — PASS.

- [ ] **Step 5: Docs** — manual chapter "For other packages" with both functions' contracts (Task 5 adds its part), `@findex dictate-transcribe-words`; README section; `make info`.

- [ ] **Step 6: Commit** — `git commit -m "Timed words for other packages: dictate-transcribe-words"`.

### Task 5: `dictate-speakers`

**Files:**
- Modify: `dictate.el` (`;;;; Timed words`); test; docs

**Interfaces:**
- Consumes: `dictate--to-wav`, `dictate--run`, `dictate--audio-directory`, `dictate--program`, `dictate-diarization-model`.
- Produces: `(dictate-speakers FILE CALLBACK)`, autoloaded; CALLBACK gets `(:turns TURNS)` in time order or `(:error MSG)`.

- [ ] **Step 1: Write the failing tests.**  Fake nemo-speech: for `diarize`, logs args and writes `{"file": "x", "segments": [{"start": 0.0, "end": 7.359, "speaker": 1}, {"start": 7.141, "end": 12.589, "speaker": 2}]}` after `-o`.
  - `dictate-test-speakers`: `:turns` equals `((:start 0.0 :end 7.359 :speaker 1) (:start 7.141 :end 12.589 :speaker 2))`; args start with `diarize`, contain `--format json`; with `dictate-diarization-model "m.gguf"` they contain `--model m.gguf`.
  - `dictate-test-speakers-failure`: fake exits 1 ⇒ `(:error …)`, no files left (as in Task 4).

- [ ] **Step 2: Run** `make test` — FAIL.

- [ ] **Step 3: Implement** like Task 4, `diarize WAV --format json -o OUT` plus `--model` when set; sort turns by `:start`.

- [ ] **Step 4: Run** `make test`, byte-compile, `make info` — PASS.

- [ ] **Step 5: Docs** — its part of "For other packages", `@findex dictate-speakers`, README; `make info`.

- [ ] **Step 6: Commit** — `git commit -m "Who speaks when, for other packages: dictate-speakers"`.

- [ ] **Step 7: Try it for real** (once, not in tests): in `emacs -Q --batch -L .`, `dictate-transcribe-words` on `/tmp/tmp.c9rkLulrj4/a.wav` (90 s of Hungarian, if still there; else any speech WAV) with `:language "hu" :speakers t :corrections nil`, and `dictate-speakers` on it; print word count, speakers seen, turn count.  Expect ~200 words, speakers 1 and 2.
