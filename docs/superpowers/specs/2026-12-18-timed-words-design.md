# Timed words, speakers and a corrections switch for other packages

Status: for approval, 2026-12-18.  Size: a project (dictate.el first;
magyarq switches over afterwards, in a design of its own).

## Why

dictate.el is where speech becomes text on this machine: live
dictation, meeting notes, file transcripts.  magyarq (Hungarian
listening practice) has its own copy of the nemo-speech plumbing
(finding the program and model, ffmpeg to WAV, one transcription call,
diarization) because dictate.el offers only finished text.  One place
for speech-to-text means one place to fix and configure it, and the
next package that wants timed words gets them for free.

What the user asked for, in their words: dictate.el should handle
live voice to text, meeting notes and timed words; be able to choose
a different language; and turn corrections on or off.

## Goals

1. **Timed words for Lisp callers.**  A public function transcribes an
   audio or video file in the background and hands its caller every
   word with its start and end time, and its speaker when asked.
2. **Speakers alone.**  A public function says who speaks when in a
   file, for callers that already have the words (magyarq's `S`).
3. **Language per call.**  A caller picks the language for one call
   without changing the user's `dictate-language`.
4. **Corrections on or off.**  The user can turn corrections off and on
   for all dictation; a caller can choose for one call.

## Non-goals

- Downloading from URLs (magyarq keeps yt-dlp).
- Grouping words into sentences or paragraphs; that is the caller's.
- A JSON or timed format for `dictate-transcribe-file`.
- Using the speech server for files; files keep using the CLI, as
  today.
- Changing magyarq in this project.

## Anti-goals

- Audio sent or kept anywhere new.  Temporary WAVs go in
  `dictate--audio-directory` (private) and are deleted when the call
  ends, success or failure.
- Live dictation, meeting notes or file transcripts behaving any
  differently while corrections are on (the default).
- A caller's choices leaking into the user's settings: no global
  `setq`; per-call values are let-bound around the work.

## Constraints

- One file, `dictate.el`; `Package-Requires` Emacs 27.1, no newer APIs
  without a fallback; byte-compiles without warnings.
- Tests in `test/dictate-test.el` with a fake nemo-speech; `make test`
  passes; every behaviour has a test.
- Docs updated together: docstrings and header command list,
  README (sections and settings table), `doc/dictate.texi` (chapter,
  settings chapter, index entries), `make info`.
- Prose style per CLAUDE.md: plain, second person, messages start
  "Dictate: ".

## Approaches

- **A. Lisp functions in dictate.el (picked by the user).**  Callers
  get words through a callback; corrections stay in Elisp where they
  live.  magyarq's Emacs side will chain: Python downloads, dictate.el
  transcribes, Python groups.
- B. A command-line tool shipped with dictate.el, writing JSON.
  Rejected: the corrections live in Elisp (`dictate-corrections`,
  `corrections.eld`) and would need a second implementation in Python.
- C. Only the language and corrections options, magyarq untouched.
  Rejected: leaves the duplication the user wants gone.

## Design

### `dictate-transcribe-words`

```elisp
(dictate-transcribe-words FILE CALLBACK &rest OPTIONS)
```

- FILE: any audio or video ffmpeg reads.  Converted to 16 kHz mono WAV
  in `dictate--audio-directory`, deleted afterwards.
- Runs `nemo-speech transcribe WAV --model … --word-times -f json -o
  OUT`, OUT also in the private directory and deleted afterwards.
  Uses `dictate-program`, `dictate-model`, `dictate-device`.
  Punctuation is the model's (as for files today).
- OPTIONS, a plist:
  - `:language` — a code ("hu"); `auto` lets the model guess; omitted
    means `dictate-language`.
  - `:speakers` — non-nil adds `--diarize` (and `--diar-model` when
    `dictate-diarization-model` is set, a new option, nil = nemo-speech's
    default).
  - `:corrections` — `t` or `nil`; omitted means
    `dictate-use-corrections`.  It means the same as the switch below:
    with corrections, fillers are left out, corrections and learnt
    corrections are made, and vocabulary boosts are passed; without,
    none of these, and the words are exactly what the model heard.
- CALLBACK is called once, in the background, with a plist:
  - success: `(:words WORDS :duration SECONDS)`, WORDS a list of
    `(:word STRING :start SECONDS :end SECONDS)` plists, with
    `:speaker INTEGER` (from 1) when speakers were asked for and found.
  - diarization failed: the transcription is run again without it, and
    the result also has `:speakers-error MESSAGE`.
  - failure: `(:error MESSAGE)`.
- Returns at once.  Counts in the mode line's job count like file
  transcripts (`dictate--jobs`).

**Corrections on timed words.**  Corrections are text rules that can
match several words or change how many there are.  Each rule is
applied to the words in order: where a rule matches a run of words,
those words are replaced by the words of MEANT, sharing the run's time
from its first start to its last end in proportion to their length,
each taking the speaker of the run's first word.  A correction to ""
removes the run.  Fillers are removed with their times.  A word's
trailing punctuation stays with it unless the rule's text replaces it.
A MEANT that is only punctuation (",") is joined to the word before
the run, keeping that word's times; at the very start it is dropped.
A MEANT that is a spoken command's words ("comma", "new line") is
written as words, as file transcripts do today: timed words have no
command parsing.  (Builder's-check calls, made without the user.)

### `dictate-speakers`

```elisp
(dictate-speakers FILE CALLBACK)
```

Runs `nemo-speech diarize WAV --format json -o OUT` (with
`--model dictate-diarization-model` when set).  CALLBACK gets
`(:turns TURNS)`, TURNS a list of `(:start S :end S :speaker N)` in
time order (turns may overlap, as nemo-speech gives them), or
`(:error MESSAGE)`.  Same temporary-file rules.

### Corrections switch

- New option `dictate-use-corrections`, default `t`.  When nil, all
  of dictate's clean-up is off (the user's choice): `dictate-corrections`
  and the learnt corrections are not made, `dictate-filler-words` are
  kept, and no vocabulary boosts are passed (neither
  `dictate-vocabulary` nor those from corrections).  Applies to live
  dictation, meetings, `dictate-transcribe-file` and
  `dictate-retranscribe`.  Spoken commands, `dictate-text-functions`,
  punctuation mode and spacing are not clean-up and stay as they are.
  One predicate decides it, used by the CLI arguments, the server
  arguments, `dictate--process-text` and `dictate--correct-transcript`.
- New command `dictate-toggle-corrections`: flips it for this Emacs
  session and says "Dictate: corrections on" / "off".
- `dictate-correct` still learns a correction while corrections are
  off, and says they are off.

### Language for files and meetings

`dictate-transcribe-file` asks for the language when
`dictate-languages` has more than one, defaulting to the current one
(same prompt as `dictate-switch-language`, "auto" included).  Its Lisp
signature gains an optional LANGUAGE.  A meeting's speaker-labelling
pass uses the language in force when the meeting started (stored on the
session); its live phrases follow language switches as they do today.
`dictate-diarization-model`, when set, is used by the meeting and file
`--diarize` runs too.

## Left to the builder

- Internal names and how the shared ffmpeg/nemo-speech steps are
  factored out of `dictate-transcribe-file` and the meeting labels.
- Test fixtures (a fake nemo-speech writing the word JSON).
- Where in the manual the new chapter goes.
