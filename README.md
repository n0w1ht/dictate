# dictate.el: offline voice typing in Emacs

Press `C-c v`, speak, press `C-c v` again, and the words are typed where
the cursor was. It all runs on your own computer: ffmpeg records the
microphone and [NeMo-Speech](https://github.com/NVIDIA/NeMo-Speech.cpp)
turns each phrase into text with the
[Orukeet](https://huggingface.co/oruk/orukeet) model. No account, no
API key, no internet.

It works phrase by phrase: each time you pause, what you just said is
typed half a second or so later while you carry on talking.

Orukeet writes capitals and punctuation itself and knows 25 European
languages (English by default, see `dictate-language`). Because it
hears one phrase at a time, it ends every phrase with a full stop;
dictate takes that back when the next phrase follows a short pause, so
a sentence you pause in the middle of stays one sentence. Pause a little
longer (1.5 seconds) between sentences, or say "period".

## Install

1. Install ffmpeg, which records the microphone, with your package
   manager. On Windows run `winget install Gyan.FFmpeg`, then **restart
   Emacs** so it sees the new PATH.

2. On Windows, let desktop apps use the microphone: Settings > Privacy &
   security > Microphone > turn on **Let desktop apps access your
   microphone**. Without it ffmpeg records silence.

3. Download a release of
   [NeMo-Speech](https://github.com/NVIDIA/NeMo-Speech.cpp/releases) for
   your system (the `vulkan` build uses the graphics card on most
   machines; `cpu` works everywhere) and unpack it into `~/.nemo-speech/`.

4. Download `orukeet-v0.1.0-f16.gguf` from
   [oruk/orukeet](https://huggingface.co/oruk/orukeet/tree/main) into
   `~/.nemo-speech/models/`. Use this "native" GGUF, not the
   `transcribe-cpp` one, which is for a different program.

5. Copy `dictate.el` to `.emacs.d/lisp/` and add to your init file:

   ```elisp
   (use-package dictate
     :load-path "lisp/"
     :bind ("C-c v" . dictate-toggle)
     :custom
     ;; Both are found under ~/.nemo-speech/ when not set.
     (dictate-program "~/.nemo-speech/nemo-speech-0.3.0-linux-x86_64-vulkan/bin/nemo-speech")
     (dictate-model "~/.nemo-speech/models/orukeet-v0.1.0-f16.gguf"))
   ```

6. Run `M-x dictate-check`. Every line should start with `OK`. If you
   have more than one microphone (laptop mic, headset), run
   `M-x dictate-select-microphone` and pick one; to keep the choice, add
   the line it shows to your init file.

The full manual is in Info: `C-h R dictate` (or `M-x dictate-manual`).
For `C-h R` to find it before dictate has loaded, add to the
`use-package` form:

```elisp
  :init
  (with-eval-after-load 'info
    (info-initialize)
    (add-to-list 'Info-directory-list
                 (expand-file-name "lisp/dictate/doc/" user-emacs-directory) t))
```

After editing `doc/dictate.texi`, rebuild it with `make info`.

### The speech server

Loading the model takes most of a second, so dictate keeps it loaded:
when you start dictating, it starts nemo-speech as a small server, and
each phrase is typed about a second sooner. It needs curl. The server
listens only on this computer (127.0.0.1, port `dictate-server-port`,
18179) and answers only dictate, with a key kept in a file only you can
read. It stops after `dictate-server-idle-minutes` (30) without
dictation, or with `M-x dictate-server-stop`, which frees the memory the
model holds (about 1.3 GB). While it starts, or if it fails, phrases are
transcribed as before, one run of nemo-speech each; `M-x dictate-check`
says which. To never start it, set `dictate-server` to nil.

## Use

- `C-c v`: start dictating at the cursor. The mode line shows
  **● Listening**, and **● Hearing you** while you speak. When you pause
  (0.7 seconds), that phrase is typed while you go on with the next
  one. Press `C-c v` again to stop; the last phrase is typed then.
- `M-x dictate-cancel`: stop, and throw away whatever wasn't typed yet.
- It works in any buffer you can type in, including the minibuffer (a
  consult search, for example). In a read-only buffer (a PDF, the readq
  dashboard) the text goes to the kill ring instead; paste it with `C-y`.
- You can keep working while it transcribes. The text goes where the
  cursor was when you started (each phrase after the last), even if you
  moved. Other buffers' mode lines say where: **● Listening → notes.org**.
- To move it, go to the new place (another buffer is fine) and say
  "voice mark" or "type here", or run `M-x dictate-mark-here`: the next
  phrase goes at the cursor. So you can type one thing while dictating
  another, e.g. fill in a form by hand while you dictate the note.
- Text is fitted to its surroundings: a space is added where needed, a
  new sentence or line starts with a capital, and when you dictate into
  the middle of a sentence the first word stays lower case.
- Recording stops on its own after 10 minutes (`dictate-max-seconds`).

### Sentences and pauses

| You say | You get |
|---|---|
| "the patient reports chest pain" (short pause) "and shortness of breath" | The patient reports chest pain and shortness of breath. |
| "she is stable" (1.5 s or more) "plan is discharge" | She is stable. Plan is discharge. |
| "she is stable period" (short pause) "plan is discharge" | She is stable. Plan is discharge. |

When phrases are joined, the first word of the second is written in
lower case, unless it is "I" or an acronym like ECG. A name at the
start of a joined phrase ("…seen by" pause "Smith") loses its capital
too; pause longer or fix it by hand. Set `dictate-sentence-pause` to nil
to keep every full stop the model writes.

If you would rather punctuate everything yourself, set
`dictate-punctuation` to `spoken`: the model then writes lower case
without punctuation, and only the marks you say are typed.

### Fixing what it gets wrong

| Command | Does |
|---|---|
| `M-x dictate-correct` | put point on a misheard word (or select a phrase), type what you meant: it is fixed there and in everything you dictate from now on |
| `M-x dictate-replay` | hear the phrase at point again (or the last one); run it again to stop |
| `M-x dictate-retranscribe` | transcribe the phrase at point again and replace its text, e.g. after adding a word to `dictate-vocabulary`; with `C-u`, say which language it was in |
| `M-x dictate-switch-language` | dictate the next phrases in the next language of `dictate-languages`; with `C-u`, pick any |
| `M-x dictate-toggle-corrections` | turn corrections, filler words and vocabulary off, to get exactly what the model heard; again to turn them back on |

Filler words ("um", "uh", "erm", "hmm") are left out, with the commas
around them: "The pain is, uh, sharp" is typed "The pain is sharp".
Only in lower case or starting a sentence, so "UM" stays, and never
after a number or joined by a hyphen. Change the list with
`dictate-filler-words`, or set it to nil to keep them.

Corrections learnt with `dictate-correct` are kept in
`.emacs.d/dictate/corrections.eld`. They match whole words in any case,
and a correction to nothing drops a word. You can also set them
yourself:

```elisp
(setq dictate-corrections '(("troponine" . "troponin")
                            ("tug a" . "toggle")))
```

Corrections fix the text after the fact. To help the recognizer hear a
word right in the first place, add drug names, eponyms and
abbreviations to `dictate-vocabulary`:

```elisp
(setq dictate-vocabulary '("troponin" "Takotsubo" "apixaban"))
```

What your corrections write is favoured too, so a word you corrected
once is heard right more often (`dictate-vocabulary-from-corrections`).

`M-x dictate-toggle-corrections` turns all of this off, and on again:
no corrections, fillers kept, no vocabulary. Set
`dictate-use-corrections` to nil to start with it off.

`dictate-correct` also adds the words of a correction to your spell
checker's personal dictionary, so they are not marked as misspelt: by
default ispell's (aspell, hunspell or enchant, whichever Emacs uses),
with only the words it doesn't know yet. To use a word list instead,
such as enchant's, which GTK apps and jinx read:

```elisp
(setq dictate-dictionary "~/.config/enchant/en_CA.dic")
```

Set it to nil to leave dictionaries alone.

Replay and retranscribe need the audio, so the last 20 phrases are kept
(`dictate-recent-phrases`) in a temporary folder only you can read,
which is deleted when Emacs exits. If you dictate patient details, keep
that in mind; set `dictate-recent-phrases` to 0 to keep none.

### Several languages

Each phrase is transcribed on its own, so you can switch language in
the middle of a dictation and the next phrase is heard in the new one:

```elisp
(setq dictate-languages '("en" "fr"))
;; Switch by voice too: say "switch language" on its own.
(add-to-list 'dictate-commands '("switch language" dictate-switch-language))
```

The mode line then shows the language while you dictate.

### Transcribing a video or recording

`M-x dictate-transcribe-file` transcribes the speech in a video or
audio file (anything ffmpeg can read: mp4, mkv, webm, mp3, m4a…) and
writes the transcript beside it: `talk.mkv` gives `talk.txt`. In Dired
the file at point is offered. It runs in the background, the mode line
shows **Transcribing…**, and the transcript opens when it is done. An
hour of speech takes a couple of minutes on a graphics card. When
`dictate-languages` has more than one language, it asks which one the
file is in (or "auto" to let the model tell); yours stays as it was.

Set `dictate-file-format` to `"srt"` or `"vtt"` for subtitles with
times instead of plain text. With `C-u`, it asks for the format and
where to write the transcript. The model punctuates the transcript even
when `dictate-punctuation` is `spoken`. `dictate-language`,
`dictate-vocabulary`, `dictate-device` and your corrections apply as
when dictating.

### Transcribing a meeting as it goes on

Open a note, put the cursor where the transcript should go, and run
`M-x dictate-meeting` when a call (Teams, Zoom, a phone app) starts. It
records what your speakers play, the others, mixed with your
microphone, you, and types each phrase after a pause, like live
dictation. The mode line shows **● Meeting**. Run it again (or press
`C-c v`) to stop. It stops on its own after 4 hours
(`dictate-meeting-max-seconds`).

Spoken commands are off: someone saying "new line" or "stop dictating"
is just typed. If a headset is plugged in,
it records the headset, since it follows the default output and input.
Recording people needs their consent; tell them.

**Who spoke.** Live text can't say who is speaking: each phrase is
transcribed on its own. So when you stop, the whole meeting is
transcribed once more with the speakers told apart (up to four), and
that replaces the live text:

```
Speaker 1: Thank you again, Dr. Lewis. We hope to have you back.

Speaker 2: Thank you for doing this. It's been a pleasure.
```

An hour's meeting takes a few minutes; the mode line shows
**Transcribing…** meanwhile. If you changed the live text during the
meeting, nothing is lost: the labelled transcript goes after it instead.
Speakers are numbered, not named, and a word or two at a change of
speaker can land on the wrong side. Now and then the model leaves out
capitals and punctuation on a whole recording, more often when it
starts in the middle of a sentence. This needs the diarization model, once:
`nemo-speech pull nemotron-diar` (100 MB). Set `dictate-meeting-speakers`
to nil to keep the live text only; set `dictate-file-speakers` to t to
label speakers in `dictate-transcribe-file` too. Speakers are labelled
in the language the meeting started in. To use another diarization
model, set `dictate-diarization-model`.

The meeting's audio is kept in a temporary folder only you can read,
and deleted once the speakers are labelled.

`dictate-meeting-input-args` says what is recorded, for PulseAudio or
PipeWire on GNU/Linux. On Windows or macOS, set it to the ffmpeg
arguments for your system's loopback device.

### Dictating in other programs

On GNU/Linux with IBus (GNOME uses it), `M-x dictate-desktop` types
into whatever program is in front: a browser, mail, a chat, a form.
Emacs still records and transcribes, so corrections, vocabulary and
voice commands work as usual; a small input method types the text.
Emacs must be running as a server or daemon.

1. Run `make ibus` in dictate's folder, once. It asks for your
   password to copy one file into `/usr/share/ibus/component/`, the
   only place IBus looks. Log out and in. (Not a US keyboard? `make
   ibus LAYOUT=de`.)
2. Settings > Keyboard > Input Sources > Add > English > **Dictate**,
   and remove your old layout. Keys pass through it unchanged.
3. Settings > Keyboard > Keyboard Shortcuts > Custom Shortcuts: a key
   that runs `emacsclient -e "(dictate-desktop)"`.

Press the key in any program, hear a tone, speak; press it again to
stop. Spacing, joining sentences, punctuation and "delete that" work
as in Emacs. But once you press a key or switch windows, what you
dictated before can't be taken back (a mouse click is not noticed, so
say "delete that" only where you left the cursor); "new line" presses
Enter, which sends a chat message; and replay and corrections need the
text in Emacs. When no window takes the text, it goes to the
clipboard.

### Your own steps

`dictate-text-functions` run on each phrase after the corrections and
before spoken commands. Each gets the text and returns the text to
type, or nil to drop the phrase:

```elisp
(add-hook 'dictate-text-functions
          (lambda (text) (replace-regexp-in-string "\\bmilligrams\\b" "mg" text)))
```

### For other packages

`dictate-transcribe-words` gives another package the words of a
recording, each with its time and, if asked, who said it. It runs in
the background and calls you back once:

```elisp
(dictate-transcribe-words "~/talk.mp4"
  (lambda (result)
    (if (plist-get result :error)
        (message "No words: %s" (plist-get result :error))
      (dolist (w (plist-get result :words))
        (message "%s at %.2f s, speaker %s"
                 (plist-get w :word) (plist-get w :start) (plist-get w :speaker)))))
  :language "hu" :speakers t :corrections nil)
```

`:language` is a code or `auto`, by default `dictate-language`;
`:corrections` nil gives exactly what the model heard, by default
`dictate-use-corrections`. If speakers can't be told apart, the words
still come, with `:speakers-error` saying why.

`dictate-speakers` says only who speaks when, for words you already
have: it calls you back with `(:turns ((:start 0.0 :end 7.4 :speaker 1)
…))`, in order of time, or `(:error …)`.

For something short you say, such as an answer in a language drill,
`dictate-record` records the microphone and `dictate-transcribe-phrase`
gives you the text, through the speech server, so it comes back in
about a second:

```elisp
(let ((recording (dictate-record)))     ; the server starts too
  (read-key "Speak, then press a key")
  (let ((wav (dictate-record-stop recording)))   ; nil if nothing was recorded
    (dictate-transcribe-phrase wav
      (lambda (result)
        (delete-file wav)
        (message "%s" (or (plist-get result :text) (plist-get result :error))))
      :language "hu" :corrections nil)))
```

The recording is a WAV in a folder only you can read; delete it when
you're done (what's left goes when Emacs exits). `:language` and
`:corrections` work as for `dictate-transcribe-words`.

## Voice commands

Say a command on its own, with a short pause before and after it:

| Say | Does |
|---|---|
| new line / new paragraph | starts a new line / a new paragraph (these also work in the middle of a phrase: "stroke volume new line cardiac output") |
| delete that / scratch that / undo | deletes the last phrase typed; say it again to go further back |
| stop dictating | stops, like pressing `C-c v` |
| voice mark / type here | the next phrases go at the cursor, wherever it is now |
| comma, period, full stop, question mark, exclamation mark | types that mark; also works as the last words of a phrase ("chest pain period") |
| colon, semicolon | types that mark, when said on its own |
| open paren / close paren, open quote / close quote | types `(` `)` or `"` `"`, anywhere in a phrase: "chest pain open paren see above close paren" gives "chest pain (see above)" |
| em dash, ellipsis / dot dot dot | types `—` or `…`, anywhere in a phrase |
| new heading / new subheading … | in Org and Markdown: a heading at the level above (or one deeper) with the rest of the phrase; the next phrase goes below it |
| new item / new checkbox … | in Org and Markdown: a new `- ` or `- [ ] ` line with the rest of the phrase; the next phrase goes on after it |
| literal … | types the command after it as words: "last menstrual literal period", "a literal new line" |

A spoken mark replaces the one the model put at the end of the phrase,
so "chest pain period" gives one full stop, and "heart rate" (pause)
"comma" gives "heart rate,". A full stop you said is never taken back.

Only "new line", "new paragraph", brackets, quotes, the em dash and the
ellipsis are recognised inside a phrase. Comma, period, full stop, question mark and exclamation mark also work
at the end of a phrase, so a phrase that really ends in "time period"
is typed as "time." unless you say "time literal period". The others count only when said on their own, so
"the colon absorbs water" is typed as it is. `M-x dictate-delete-last`
does the same as "delete that". `C-/` also takes back one phrase at a
time, and leaves what you typed yourself as separate steps.

Add your own in `dictate-commands`. Each entry is the words, then a
string to type or a function to call where the text goes, then t if it
should also work inside a phrase, `end` if it should also work as
the last words of one, or `text` for a function that takes the rest of
the phrase and types it where dictation goes (like `dictate-new-item`):

```elisp
(add-to-list 'dictate-commands
             '("sign off" (lambda () (insert "\n\nKind regards,"))))
```

Headings and items work anywhere in a phrase: "seen today, new heading
plan" (pause) "follow up in two weeks" gives

```org
Seen today,
* Plan
Follow up in two weeks.
```

"new item buy milk" (pause) "and eggs" gives `- Buy milk and eggs.`
Elsewhere than Org and Markdown the words are typed as said.

### Commands that take what you say next

With `rest` as the third element, the words start a phrase and the
rest of the phrase goes to the function: "add a task, call the
pharmacy" files a task without leaving what you are writing. The
function runs in the buffer you are in; the dictated text stays where
it was, and the echo area says what was done. Said on its own
("add a task"), the command is typed as text.

Since you may not be looking, these commands and "voice mark" play a
short high tone when done and a low one when the command failed
(`dictate-command-feedback`: a sound file, a function, or nil for
quiet). With speakers rather than a headset the tone is short enough
not to be taken for speech.

```elisp
(defun my/dictate-task (text)
  (let ((org-capture-templates
         '(("t" "Task" entry (file+headline "~/notes/inbox.org" "Tasks")
            "* TODO %i" :immediate-finish t))))
    (org-capture-string text "t")))

(add-to-list 'dictate-commands '("add a task" my/dictate-task rest))
(add-to-list 'dictate-commands
             '("look up" (lambda (s) (browse-url (concat "https://duckduckgo.com/?q="
                                                         (url-hexify-string s))))
               rest))
```

## Settings

| Variable | Default | What it does |
|---|---|---|
| `dictate-program` | nil | nemo-speech; nil finds it on PATH or under `~/.nemo-speech/` (newest release) |
| `dictate-model` | nil | `.gguf` model; nil uses the newest in `~/.nemo-speech/models/` |
| `dictate-nemo-directory` | `"~/.nemo-speech/"` | where the two above are looked for |
| `dictate-language` | `"en"` | language code; nil lets the model guess (poorly, on short phrases) |
| `dictate-punctuation` | `model` | `model` punctuates for you; `spoken` types only the marks you say |
| `dictate-sentence-pause` | 1.5 | seconds of pause that end a sentence; shorter pauses join phrases; nil never joins |
| `dictate-vocabulary` | nil | words the recognizer should favour |
| `dictate-corrections` | nil | (HEARD . MEANT) pairs fixed in every phrase, besides those learnt by `dictate-correct` |
| `dictate-use-corrections` | t | make corrections, leave out fillers and favour your vocabulary; nil gives exactly what the model heard (`dictate-toggle-corrections`) |
| `dictate-corrections-file` | `.emacs.d/dictate/corrections.eld` | where `dictate-correct` keeps what it learns |
| `dictate-vocabulary-from-corrections` | t | the recognizer also favours what corrections write |
| `dictate-dictionary` | `ispell` | where `dictate-correct` adds corrected words: ispell's personal dictionary, a word list file, or nil |
| `dictate-command-feedback` | `tone` | sound when a command you may not see is done: `tone`, a sound file, a function, or nil |
| `dictate-text-functions` | nil | functions that change each phrase before it is typed |
| `dictate-recent-phrases` | 20 | phrases whose audio is kept for replay and retranscribe; 0 keeps none |
| `dictate-play-program` | `"ffplay"` | plays a phrase (`dictate-play-args` are its arguments) |
| `dictate-languages` | `("en")` | languages `dictate-switch-language` goes through |
| `dictate-server` | t | keep the model loaded in a server on this computer, so phrases come about a second sooner |
| `dictate-server-port` | 18179 | port on 127.0.0.1 the server listens on |
| `dictate-server-idle-minutes` | 30 | stop the server after this long without dictation; nil keeps it until Emacs exits |
| `dictate-device` | nil | `"cpu"`, `"vulkan"`, `"cuda"`, `"metal"`; nil picks the graphics card when it can |
| `dictate-extra-args` | nil | more arguments for `nemo-speech transcribe` |
| `dictate-file-format` | `"text"` | what `dictate-transcribe-file` writes: `"text"`, `"srt"` or `"vtt"` |
| `dictate-microphone` | nil | microphone name; nil uses the default |
| `dictate-live` | t | phrase by phrase; nil types everything after you stop |
| `dictate-live-pause` | 0.7 | seconds of quiet that end a phrase |
| `dictate-live-max-phrase` | 25 | longest phrase in seconds |
| `dictate-live-max-gap` | 5 | seconds of quiet sound before a phrase sent with it, so soft words are never lost |
| `dictate-live-sensitivity` | 3.0 | how much louder than background noise speech must be |
| `dictate-live-min-level` | 150 | quietest sound counted as speech |
| `dictate-live-show-level` | nil | show loudness/threshold in the mode line, for tuning |
| `dictate-audio-filter` | `"highpass=f=100"` | ffmpeg filter on the mic; the default cuts low rumble (fans, hum) |
| `dictate-literal-word` | `"literal"` | said before a command's words, types them instead; nil for none |
| `dictate-filler-words` | um, uh, erm, hmm | words left out of what you dictate, with the commas around them; nil keeps them |
| `dictate-smart-spacing` | t | fit spaces and capitals to the text around |
| `dictate-max-seconds` | 600 | longest recording |
| `dictate-meeting-input-args` | speakers + default mic | what `dictate-meeting` records (ffmpeg arguments) |
| `dictate-meeting-max-seconds` | 14400 | longest meeting |
| `dictate-meeting-speakers` | t | after a meeting, transcribe it again with who spoke |
| `dictate-file-speakers` | nil | label who spoke in `dictate-transcribe-file` |
| `dictate-diarization-model` | nil | the model that tells speakers apart; nil is NeMo-Speech's own |
| `dictate-keep-audio` | nil | keep the last recording as `last.wav` in `dictate-directory` (`.emacs.d/dictate/`) |
| `dictate-commands` | see above | spoken commands |
| `dictate-after-insert-hook` | nil | functions run with the start and end of the text |

## If something goes wrong

- **Transcripts are poor**: use a headset or a mic close to your mouth
  if you have one; `M-x dictate-select-microphone` picks it (on
  GNU/Linux it lists PulseAudio/PipeWire sources). A laptop's built-in
  mic picks up fan noise and its own vibration.
- **Text comes out in another language**: set `dictate-language`.
- **Full stops in the middle of sentences**: you paused longer than
  `dictate-sentence-pause`; raise it to 2.0. **Sentences run together**:
  lower it, or say "period".
- **"nothing was recorded: ... Could not find audio only device"**: the
  microphone name is wrong. Run `M-x dictate-select-microphone`.
- **"heard nothing"** every time: check the microphone permission
  (Windows, step 2), and that the right microphone is picked. Set
  `dictate-keep-audio` to t and play `.emacs.d/dictate/last.wav` to hear
  what was recorded.
- **Phrases never end, or end in the middle of words**: turn on
  `dictate-live-show-level` and watch the two numbers in the mode
  line. The first (loudness) should be above the second (threshold)
  while you speak and below it in pauses. With a noisy fan or room,
  raise `dictate-live-sensitivity` or `dictate-live-min-level`; if quiet
  speech is missed, lower them. If you pause a lot mid-sentence, raise
  `dictate-live-pause` to 1.0.
- **"nemo-speech failed: ..."**: the message ends with what nemo-speech
  said. Run `M-x dictate-check` to see which program and model are used.
  If the graphics card is the problem, set `dictate-device` to `"cpu"`.
- **"speech server unavailable (...)"**: dictation goes on without it,
  a little slower, and it is tried again the next time you dictate. If
  it says the port is in use, another program has port 18179: set
  `dictate-server-port` to another number. The server's own messages
  are in the hidden buffer ` *dictate-server*`.

Recording uses PulseAudio on GNU/Linux, DirectShow on Windows and
AVFoundation on macOS; set `dictate-microphone` or `dictate-input-args`
to choose another input.

## Tests

```
emacs -Q --batch -L . -l test/dictate-test.el -f ert-run-tests-batch-and-exit
```

The recording tests need ffmpeg; they read a file instead of the
microphone and use a fake nemo-speech. To use the real one, set
`DICTATE_TEST_NEMO` and `DICTATE_TEST_MODEL`, and `DICTATE_TEST_WAV`
to a recording of speech.
