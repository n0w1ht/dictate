;;; dictate.el --- Offline voice dictation with Orukeet and NeMo-Speech -*- lexical-binding: t; -*-

;; Author: n0w1ht
;; Version: 1.0.0
;; Package-Requires: ((emacs "27.1"))
;; Keywords: convenience, multimedia
;; URL: https://github.com/n0w1ht/dictate

;;; Commentary:

;; Speak, and the words are typed where point was.  Everything runs on
;; your own computer: ffmpeg records the microphone and NeMo-Speech
;; (NVIDIA's speech runtime) turns each phrase into text with the
;; Orukeet model.  No account, no API key, no internet.
;;
;;   C-c v        start dictating; each phrase is typed when you pause;
;;                press again to stop
;;   M-x dictate-cancel              stop without transcribing
;;   M-x dictate-select-microphone   pick the microphone
;;   M-x dictate-check               show what is installed and found
;;   M-x dictate-server-stop         free the memory the model holds
;;
;; After dictating:
;;
;;   M-x dictate-correct          fix a misheard word here and from now on
;;   M-x dictate-toggle-corrections  turn corrections, fillers and vocabulary off or on
;;   M-x dictate-replay           hear the phrase at point again
;;   M-x dictate-retranscribe     transcribe the phrase at point again
;;   M-x dictate-switch-language  dictate the next phrases in another language
;;   M-x dictate-mark-here        type what you dictate at point from now on
;;
;; Without the microphone:
;;
;;   M-x dictate-transcribe-file  transcribe a video or audio file into
;;                                text or subtitles beside it
;;   M-x dictate-meeting          type a call (speakers and microphone)
;;                                as it goes on; again to stop
;;
;; In other programs (GNU/Linux with IBus):
;;
;;   M-x dictate-desktop          type in the program in front; bind it
;;                                to a desktop key with emacsclient
;;
;; Unpack a NeMo-Speech release (github.com/NVIDIA/NeMo-Speech.cpp)
;; into ~/.nemo-speech/ and put orukeet-v0.1.0-f16.gguf (from
;; huggingface.co/oruk/orukeet) in ~/.nemo-speech/models/, or set
;; `dictate-program' and `dictate-model'.
;;
;; The model stays loaded between phrases in a small server that only
;; this Emacs can use, listening on 127.0.0.1; see `dictate-server'.
;;
;; Orukeet writes capitals and punctuation itself.  Each phrase comes
;; back as a sentence of its own, so a phrase that follows a short pause
;; is joined to the one before it; see `dictate-sentence-pause'.  You can
;; still say "period", "comma", "new line", "new paragraph", "open
;; paren", "open quote", "em dash", "delete that" and "stop dictating";
;; see `dictate-commands'.  Say "literal" before a command to type its
;; words.  "um" and "uh" are left out; see `dictate-filler-words'.  In
;; Org and Markdown, "new heading", "new subheading", "new item" and
;; "new checkbox" start one with the rest of the phrase.  Set
;; `dictate-punctuation' to `spoken' to have only the punctuation you say.
;;
;; Set `dictate-live' to nil to have everything typed at once after you
;; stop instead.
;;
;; Works in any buffer you can type in, including the minibuffer.  In a
;; read-only buffer (a PDF, the readq dashboard) the text goes to the kill
;; ring instead, ready for C-y.
;;
;; The microphone is read through PulseAudio on GNU/Linux, DirectShow on
;; Windows and AVFoundation on macOS.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'seq)
(require 'json)

;;;; Options

(defgroup dictate nil
  "Offline voice dictation with Orukeet and NeMo-Speech."
  :group 'convenience
  :prefix "dictate-")

;;;;; Speech recognition

(defcustom dictate-nemo-directory "~/.nemo-speech/"
  "Folder searched for nemo-speech, and its models/ folder for a model.
Used when `dictate-program' or `dictate-model' is nil."
  :type 'directory)

(defcustom dictate-program nil
  "The NeMo-Speech command line program (nemo-speech).
When nil, look for nemo-speech on PATH, then under
`dictate-nemo-directory', taking the newest release found."
  :type '(choice (const :tag "Find automatically" nil) file))

(defcustom dictate-model nil
  "The speech model file (*.gguf) for NeMo-Speech.
When nil, use the newest .gguf file in the models/ folder of
`dictate-nemo-directory'."
  :type '(choice (const :tag "Find automatically" nil) file))

(defcustom dictate-language "en"
  "Language you dictate in, as a code such as \"en\" or \"de\".
Orukeet knows 25 European languages and can guess which one is spoken,
but guesses badly on short phrases; nil lets it guess."
  :type '(choice (const :tag "Detect" nil) string))

(defcustom dictate-punctuation 'model
  "Who punctuates the text.
`model': the model writes capitals and punctuation; you can still say
\"period\" or \"comma\".  `spoken': the model writes lower case without
punctuation, and only the punctuation you say is typed."
  :type '(choice (const :tag "The model" model)
                 (const :tag "Only what I say" spoken)))

(defcustom dictate-vocabulary nil
  "Words and phrases the recognizer should favour.
Drug names, eponyms, abbreviations: anything it keeps getting wrong.
Each is passed to nemo-speech as a --speech-context phrase."
  :type '(repeat string))

(defcustom dictate-device nil
  "Where NeMo-Speech runs the model: \"cpu\", \"vulkan\", \"cuda\" or \"metal\".
nil lets it choose, which uses the graphics card when it can."
  :type '(choice (const :tag "Automatic" nil) string))

(defcustom dictate-extra-args nil
  "More arguments for nemo-speech transcribe."
  :type '(repeat string))

(defcustom dictate-server t
  "When non-nil, keep the speech model loaded between phrases.
nemo-speech then runs as a small server on this computer, started when
you dictate, and each phrase is typed about a second sooner.  It
listens only on 127.0.0.1 and answers only dictate.  Phrases are
transcribed as before while it starts, or if it fails.  Needs curl."
  :type 'boolean)

(defcustom dictate-server-port 18179
  "Port on 127.0.0.1 where the speech server of `dictate-server' listens."
  :type 'integer)

(defcustom dictate-server-idle-minutes 30
  "Stop the speech server after this many minutes without dictation.
That frees the memory the model holds.  nil keeps it until Emacs exits."
  :type '(choice (const :tag "Until Emacs exits" nil) number))

(defcustom dictate-file-format "text"
  "What `dictate-transcribe-file' writes.
\"text\" is plain text; \"srt\" and \"vtt\" are subtitles with times."
  :type '(choice (const :tag "Plain text" "text")
                 (const :tag "SubRip subtitles" "srt")
                 (const :tag "WebVTT subtitles" "vtt")))

;;;;; Recording

(defcustom dictate-ffmpeg-program "ffmpeg"
  "The ffmpeg program used to record the microphone."
  :type 'string)

(defcustom dictate-microphone nil
  "The microphone to record from.
On GNU/Linux, a PulseAudio source (nil means \"default\").  On Windows,
the DirectShow device name, as listed by `dictate-select-microphone';
nil uses the first microphone found.  On macOS, an AVFoundation audio
index (nil means \"0\")."
  :type '(choice (const :tag "Default" nil) string))

(defcustom dictate-input-args nil
  "Arguments that tell ffmpeg where to record from.
When nil, they are built from `system-type' and `dictate-microphone'.
For example (\"-f\" \"pulse\" \"-i\" \"alsa_input.usb-headset\")."
  :type '(repeat string))

(defcustom dictate-audio-filter "highpass=f=100"
  "An ffmpeg audio filter applied to the microphone, or nil for none.
The default cuts the low rumble (fans, hum, a laptop's own vibration)
below 100 Hz, which is not speech but drowns it out and keeps pauses
from being heard."
  :type '(choice (const :tag "None" nil) string))

(defcustom dictate-max-seconds 600
  "Stop recording on its own after this many seconds."
  :type 'integer)

(defcustom dictate-meeting-input-args
  '("-f" "pulse" "-i" "@DEFAULT_MONITOR@" "-f" "pulse" "-i" "@DEFAULT_SOURCE@"
    "-filter_complex" "amix=inputs=2:duration=longest:normalize=0,highpass=f=100")
  "Arguments that tell ffmpeg what `dictate-meeting' records.
The default mixes what the speakers play (the others in a call) with
the default microphone (you), through PulseAudio or PipeWire.  A
filter here takes the place of `dictate-audio-filter'."
  :type '(repeat string))

(defcustom dictate-meeting-max-seconds 14400
  "Stop transcribing a meeting on its own after this many seconds."
  :type 'integer)

(defcustom dictate-meeting-speakers t
  "When non-nil, label who speaks once a meeting is over.
The whole recording is transcribed again with speaker labels
\(\"Speaker 1:\"), a blank line between turns, and replaces the text
typed during the meeting.  If you changed that text meanwhile, the
labelled transcript goes after it instead.  Needs the diarization
model: run \"nemo-speech pull nemotron-diar\" once."
  :type 'boolean)

(defcustom dictate-file-speakers nil
  "When non-nil, `dictate-transcribe-file' labels who speaks.
See `dictate-meeting-speakers'."
  :type 'boolean)

(defcustom dictate-diarization-model nil
  "The model that tells speakers apart, a .gguf file or a model name.
When nil, NeMo-Speech's own (Nemotron-3-Diarization)."
  :type '(choice (const :tag "NeMo-Speech's own" nil) string))

(defcustom dictate-stop-timeout 4
  "Seconds to wait for ffmpeg to finish after asking it to stop."
  :type 'number)

(defcustom dictate-directory (locate-user-emacs-file "dictate/")
  "Folder where `dictate-keep-audio' keeps the last recording."
  :type 'directory)

(defcustom dictate-keep-audio nil
  "When non-nil, keep the last recording as last.wav in `dictate-directory'."
  :type 'boolean)

;;;;; Phrases

(defcustom dictate-live t
  "When non-nil, type each phrase as soon as you pause.
You keep talking while earlier phrases are transcribed.  When nil,
everything is transcribed in one go after you stop, which punctuates
long dictations a little better."
  :type 'boolean)

(defcustom dictate-live-pause 0.7
  "Seconds of quiet that end a phrase in live mode."
  :type 'number)

(defcustom dictate-sentence-pause 1.5
  "Pause, in seconds, that the model's full stop at the end of a phrase needs.
The model sees one phrase at a time, so it ends each with a full stop
and starts each with a capital.  When the next phrase came after a
shorter pause, the sentence is taken to go on: the full stop is taken
back and the next word is written in lower case.  nil keeps the
model's punctuation as it is."
  :type '(choice (const :tag "Never join phrases" nil) number))

(defcustom dictate-live-max-phrase 25
  "Longest phrase in live mode, in seconds.
After 80% of this, a quarter second pause is enough to end it."
  :type 'number)

(defcustom dictate-live-min-speech 0.3
  "Seconds of sound a phrase needs; shorter ones (a cough) are dropped."
  :type 'number)

(defcustom dictate-live-max-gap 5
  "Seconds of sound before a phrase that are transcribed with it.
Sound between phrases that was too quiet to count as speech is sent
with the next phrase, so soft words are not lost; this caps how much."
  :type 'number)

(defcustom dictate-live-sensitivity 3.0
  "How much louder than the background noise speech must be.
Raise it if background noise keeps phrases from ending; lower it if
quiet speech is missed."
  :type 'number)

(defcustom dictate-live-min-level 150
  "Lowest loudness (mean sample size, out of 32768) counted as speech."
  :type 'integer)

(defcustom dictate-live-show-level nil
  "When non-nil, show the loudness and the speech threshold in the mode line.
Useful for tuning `dictate-live-sensitivity' and `dictate-live-min-level'."
  :type 'boolean)

;;;;; Text

(defcustom dictate-smart-spacing t
  "When non-nil, fit the dictated text to the text around it.
A space is added before or after when needed, a new line or sentence
starts with a capital, and the first word is written in lower case
when you dictate into the middle of a sentence."
  :type 'boolean)

(defcustom dictate-filler-words '("um" "uh" "erm" "hmm")
  "Words that are left out of what you dictate.
The commas around them go too: \"The pain is, uh, sharp\" is typed
\"The pain is sharp\".  Only in lower case or with a capital at the
start of a sentence: \"UM\" and \"ER\" stay, and so does a word after
a number (\"5 mm\") or joined by a hyphen.  nil keeps everything said."
  :type '(repeat string))

(defcustom dictate-commands
  '(("new line" "\n" t)
    ("new paragraph" "\n\n" t)
    ("delete that" dictate-delete-last)
    ("scratch that" dictate-delete-last)
    ("undo" dictate-delete-last)
    ("stop dictating" dictate-stop-dictating)
    ("voice mark" dictate-mark-here)
    ("type here" dictate-mark-here)
    ("comma" "," end)
    ("period" "." end)
    ("full stop" "." end)
    ("question mark" "?" end)
    ("exclamation mark" "!" end)
    ("colon" ":")
    ("semicolon" ";")
    ("open paren" " (" t)
    ("close paren" ")" t)
    ("open quote" " \"" t)
    ("close quote" "\"" t)
    ("em dash" "—" t)
    ("ellipsis" "…" t)
    ("dot dot dot" "…" t)
    ("new heading" dictate-new-heading text)
    ("new subheading" dictate-new-subheading text)
    ("new item" dictate-new-item text)
    ("new checkbox" dictate-new-checkbox text))
  "Spoken commands, as (WORDS ACTION WHERE).
WORDS are what you say, in any case; they are also found run together
\(\"newline\") or hyphenated.  ACTION is a string to type, or a function
called with point where dictation types; it may insert text there.
A command is only taken as one when it is said on its own, between
pauses, unless WHERE says otherwise: t means it also works in the
middle of a phrase (\"stroke volume new line cardiac output\"), which
suits words you would never dictate as text; `end' means it also works
as the last words of a phrase (\"chest pain period\").

`rest' means the words start a phrase and the rest of it is for ACTION,
a function called with that text as its argument (\"add a task call
the pharmacy\").  It runs in the selected window's buffer, not where
dictation types, which stays where it was.  Said on its own, without
more words, the command is typed as text.

`text' means the words may come anywhere in a phrase: what was said
before them is typed first, and ACTION is called where dictation types,
with the rest of the phrase (up to another such command) as its
argument, maybe \"\".  It returns non-nil when it did something;
otherwise the words are typed as text.  \"new item buy milk\" starts a
list item in Org and Markdown, and is typed as said elsewhere.

A string typed by a command goes right after the word before it.
One that starts with a space, like \" (\", keeps a space before it,
except at the start of a line: \"chest pain open paren see above close
paren\" gives \"chest pain (see above)\".  A punctuation mark typed by
a command replaces one the model wrote just before it, so \"chest pain
period\" gives one full stop, not two.

Say `dictate-literal-word' (\"literal\") before a command's words to
type them instead: \"last menstrual literal period\"."
  :type '(repeat (list (string :tag "Words")
                       (choice (string :tag "Type")
                               (function :tag "Call"))
                       (choice (const :tag "Only on its own" nil)
                               (const :tag "Also inside a phrase" t)
                               (const :tag "Also at the end of a phrase" end)
                               (const :tag "Followed by words for the function" rest)
                               (const :tag "Anywhere, with the rest of the phrase, where text goes" text)))))

(defcustom dictate-literal-word "literal"
  "Word that makes the command said right after it be typed as words.
\"a literal new line\" types \"a new line\", and \"last menstrual
literal period\" types \"last menstrual period\".  Before words that
are not a command, it is typed as it is.  nil: no such word."
  :type '(choice (const :tag "None" nil) string))

(defcustom dictate-after-insert-hook nil
  "Hook run after dictated text is inserted.
Each function gets the start and end of the inserted text, and runs in
the buffer where it was inserted."
  :type 'hook)

(defcustom dictate-text-functions nil
  "Functions that change each transcribed phrase before it is typed.
Each gets the text and returns the text to type, or nil to drop the
phrase.  They run after `dictate-corrections' and before spoken
commands are looked for, in order."
  :type 'hook)

;;;;; Corrections, replay and languages

(defcustom dictate-corrections nil
  "Words the recognizer gets wrong, as (HEARD . MEANT) pairs.
HEARD is matched as whole words in any case; MEANT keeps its own
capitals, or follows those of HEARD when it has none.  Corrections
made with \\[dictate-correct] are kept in `dictate-corrections-file'
and apply as well."
  :type '(alist :key-type (string :tag "Heard") :value-type (string :tag "Meant")))

(defcustom dictate-use-corrections t
  "Whether dictate cleans up what it hears.
When non-nil, `dictate-corrections' and the corrections you taught it
are made, `dictate-filler-words' are left out, and the recognizer
favours `dictate-vocabulary' and what your corrections write.  When
nil, none of this: you get exactly what the model heard.  Toggle it
with \\[dictate-toggle-corrections]."
  :type 'boolean)

(defcustom dictate-corrections-file
  (expand-file-name "corrections.eld" (locate-user-emacs-file "dictate/"))
  "File where \\[dictate-correct] keeps the corrections it learns."
  :type 'file)

(defcustom dictate-vocabulary-from-corrections t
  "When non-nil, the recognizer also favours what your corrections write.
The MEANT of each correction that has words in it (not \",\" or \"\")
is passed along with `dictate-vocabulary', so a word you corrected is
more often heard right in the first place."
  :type 'boolean)

(defcustom dictate-dictionary 'ispell
  "Where \\[dictate-correct] adds the words you correct to, for spell checking.
`ispell': your personal dictionary of ispell (aspell, hunspell or
enchant, as `ispell-program-name' says), with the words it does not
know yet.  A file name: a word list, one per line, such as enchant's
\"~/.config/enchant/en_CA.dic\", with the words not in it yet.
nil: nowhere."
  :type '(choice (const :tag "Ispell's personal dictionary" ispell)
                 (file :tag "Word list file")
                 (const :tag "Nowhere" nil)))

(defcustom dictate-recent-phrases 20
  "How many recent phrases keep their audio, for \\[dictate-replay].
The audio is kept in a private temporary folder that is deleted when
Emacs exits.  0 keeps none: each recording is deleted once transcribed."
  :type 'integer)

(defcustom dictate-play-program "ffplay"
  "Program that plays a phrase's audio for \\[dictate-replay]."
  :type 'string)

(defcustom dictate-play-args '("-nodisp" "-autoexit" "-loglevel" "quiet")
  "Arguments for `dictate-play-program', before the file name."
  :type '(repeat string))

(defcustom dictate-command-feedback 'tone
  "How a spoken command whose effect you may not see says it is done.
That is \"voice mark\" and the commands that take what you say next
\(`rest' in `dictate-commands').  `tone': a short high tone when done,
a low one when it failed, played by ffplay (`dictate-play-program').
A string: a sound file played when done; a failure beeps.  A function
is called with `done' or `failed'.  nil: quiet.  The echo area says
what was done in any case."
  :type '(choice (const :tag "A tone" tone)
                 (file :tag "Sound file")
                 (function :tag "Function")
                 (const :tag "Quiet" nil)))

(defcustom dictate-languages '("en")
  "Languages \\[dictate-switch-language] goes through, as codes like \"fr\".
With more than one, the mode line shows the language while you dictate."
  :type '(repeat string))

(defface dictate-recording '((t :inherit error :weight bold))
  "Face of the mode line note while recording.")

(defface dictate-transcribing '((t :inherit warning))
  "Face of the mode line note while transcribing.")

;;;; State

(cl-defstruct (dictate--session (:constructor dictate--session-create))
  "One dictation: a recording and the transcription of its phrases."
  process           ; ffmpeg
  marker            ; where the next text goes
  live              ; non-nil to type phrase by phrase
  meeting           ; non-nil for `dictate-meeting': no spoken commands
  audio             ; a meeting's whole recording, raw samples, or nil
  (unsaved nil)     ; its samples not yet written, newest first
  (unsaved-bytes 0) ; their length
  start             ; marker where a meeting's text begins
  language          ; `dictate-language' when it started, for a meeting's labels
  typed             ; the meeting's text as dictate last left it
  edited            ; non-nil once you changed the meeting's text
  stopping cancelled done
  ;; Audio
  (pending "")      ; bytes that do not yet fill a frame
  chunks            ; one-shot mode: everything recorded, newest first
  ;; Pause detection, in live mode
  frames            ; frames of the current phrase, newest first
  (count 0)         ; frames in the current phrase
  (speech 0)        ; frames in the current phrase that were loud enough
  (silence 0)       ; quiet frames since the last loud one in the phrase
  preroll           ; quiet frames before the phrase, newest first
  levels            ; levels of recent frames, newest first
  (levels-count 0)  ; length of levels
  floor             ; estimate of the background noise level
  since             ; every frame since the last phrase sent, newest first
  (since-count 0)   ; length of since
  sent              ; non-nil once a phrase was queued for transcription
  (level 0)         ; level of the last frame
  quiet             ; frames since the last loud one, across phrases
  gap               ; seconds of quiet before the current phrase
  ;; Transcription
  queue             ; phrases waiting to be transcribed, oldest first;
                    ; each a plist (:wav FILE :gap SECONDS :language CODE)
  busy              ; non-nil while nemo-speech runs
  ;; Typing
  period            ; end of the last phrase, when the model ended it with "."
  copied            ; non-nil once text went to the kill ring
  history           ; (START . END) markers of what was typed, newest first
  heading           ; non-nil when the next phrase is a heading's text
  ;; Typing in other programs, for `dictate-desktop'
  desktop           ; what the program in front got from dictate, or nil
  desktop-serial)   ; the engine's count of keys and focus changes then

(defvar dictate--recording nil
  "The session that is recording, or nil.")

(defvar dictate--last-session nil
  "The most recent session, for `dictate-delete-last'.")

(defvar dictate--command-session nil
  "The session whose spoken command is being carried out.")

(defvar dictate--marker-moved nil
  "Set by `dictate-mark-here' when a spoken command moved where text goes.")

(defvar dictate--jobs 0
  "Number of transcriptions running.")

(defvar dictate--program-cache nil
  "Program found by `dictate--program', as (DIRECTORY . PROGRAM).")

(defvar dictate--phrases nil
  "Recent phrases, newest first, for `dictate-replay' and `dictate-retranscribe'.
Each is a plist: :wav, the audio file or nil; :language; :start and
:end, markers around the text it typed, or nil when it typed none.")

(defvar dictate--audio-directory nil
  "Private folder holding the audio of `dictate--phrases', or nil.")

;;;; Mode line

(defconst dictate--mode-line '(:eval (dictate--mode-line-string))
  "Mode line construct added to `global-mode-string'.")

(defun dictate--mode-line-string ()
  "Return the mode line note for the current state."
  (concat
   (when-let* ((session dictate--recording))
     (propertize
      (concat
       (cond ((dictate--session-stopping session) " ● stopping")
             ((dictate--session-meeting session) " ● Meeting")
             ((not (dictate--session-live session)) " ● Dictating")
             ((dictate--session-frames session) " ● Hearing you")
             (t " ● Listening"))
       ;; In other buffers, say where the text goes.
       (let* ((marker (dictate--session-marker session))
              (buffer (and marker (marker-buffer marker))))
         (cond ((dictate--desktop-p session) " → desktop")
               ((and buffer (not (eq buffer (current-buffer))))
                (format " → %s" (buffer-name buffer)))))
       (when (cdr dictate-languages)
         (format " [%s]" (or dictate-language "auto")))
       (when (and dictate-live-show-level (dictate--session-live session))
         (format " %d/%d" (dictate--session-level session)
                 (dictate--threshold session))))
      'face 'dictate-recording
      'help-echo (substitute-command-keys "\\[dictate-toggle] stops dictating")))
   (when (> dictate--jobs 0)
     (propertize " Transcribing…" 'face 'dictate-transcribing))))

(defun dictate--update-mode-line ()
  "Show or hide the mode line note."
  (if (or dictate--recording (> dictate--jobs 0))
      (progn
        (unless (listp global-mode-string)
          (setq global-mode-string (list global-mode-string)))
        (unless (member dictate--mode-line global-mode-string)
          (setq global-mode-string
                (append global-mode-string (list dictate--mode-line)))))
    (when (listp global-mode-string)
      (setq global-mode-string
            (delete dictate--mode-line global-mode-string))))
  (force-mode-line-update t))

;;;; Finding programs and models

(defun dictate--ffmpeg ()
  "Return the ffmpeg program, or signal an error."
  (or (executable-find dictate-ffmpeg-program)
      (user-error "Dictate: ffmpeg not found; install it with your package manager (on Windows: winget install Gyan.FFmpeg, then restart Emacs)")))

(defun dictate--newest-version (files)
  "Return the file in FILES whose name has the highest version number."
  (car (sort (copy-sequence files)
             (lambda (a b) (string-version-lessp b a)))))

(defun dictate--program (&optional noerror)
  "Return the nemo-speech program.
Signal an error when it cannot be found, unless NOERROR."
  (let ((dir (expand-file-name dictate-nemo-directory)))
    (or (and dictate-program
             (or (executable-find dictate-program)
                 (let ((file (expand-file-name dictate-program)))
                   (and (file-executable-p file) file))))
        (executable-find "nemo-speech")
        (and dictate--program-cache
             (equal (car dictate--program-cache) dir)
             (file-executable-p (cdr dictate--program-cache))
             (cdr dictate--program-cache))
        (when-let* ((found (and (file-directory-p dir)
                               (dictate--newest-version
                                (seq-filter
                                 (lambda (f) (and (file-regular-p f)
                                                  (file-executable-p f)))
                                 (directory-files-recursively
                                  dir "\\`nemo-speech\\(?:\\.exe\\)?\\'"))))))
          (setq dictate--program-cache (cons dir found))
          found)
        (unless noerror
          (user-error "Dictate: nemo-speech not found; set `dictate-program'")))))

(defun dictate--model (&optional noerror)
  "Return the speech model file.
Signal an error when there is none, unless NOERROR."
  (or (and dictate-model (expand-file-name dictate-model))
      (let ((dir (expand-file-name "models" dictate-nemo-directory)))
        (and (file-directory-p dir)
             (car (sort (directory-files dir t "\\.gguf\\'")
                        #'file-newer-than-file-p))))
      (unless noerror
        (user-error "Dictate: no model found; set `dictate-model'"))))

;;;; Microphones

(defun dictate--parse-dshow-devices (text)
  "Return the audio devices in ffmpeg's DirectShow device list TEXT.
Each device is (NAME . ALTERNATIVE-NAME); the second may be nil."
  (let ((section nil) (devices nil) (last nil))
    (dolist (line (split-string text "\n"))
      (cond
       ((string-match-p "DirectShow audio devices" line)
        (setq section 'audio last nil))
       ((string-match-p "DirectShow video devices" line)
        (setq section 'video last nil))
       ((string-match "Alternative name \"\\(.*\\)\"" line)
        (when last
          (setcdr last (match-string 1 line))
          (setq last nil)))
       ((string-match "\\] +\"\\(.*\\)\"\\(?: +(\\([a-z, ]+\\))\\)?" line)
        (let ((name (match-string 1 line))
              (kind (match-string 2 line)))
          (if (if kind (string-match-p "audio" kind) (eq section 'audio))
              (push (setq last (list name)) devices)
            (setq last nil))))))
    (nreverse devices)))

(defun dictate--parse-pulse-sources (text)
  "Return the microphones in TEXT, the output of \"pactl list sources\".
Each is (DESCRIPTION . NAME); monitors of speakers are left out."
  (let ((sources nil) (name nil))
    (dolist (line (split-string text "\n"))
      (cond
       ((string-match "^[ \t]*Name: \\(.*\\)" line)
        (setq name (string-trim (match-string 1 line))))
       ((and name (string-match "^[ \t]*Description: \\(.*\\)" line))
        (unless (string-suffix-p ".monitor" name)
          (push (cons (string-trim (match-string 1 line)) name) sources))
        (setq name nil))))
    (nreverse sources)))

(defun dictate--call (program &rest args)
  "Run PROGRAM with ARGS and return what it printed, read as UTF-8."
  (with-temp-buffer
    (let ((coding-system-for-read 'utf-8)
          (process-environment (cons "LC_ALL=C" process-environment)))
      (apply #'call-process program nil t nil args))
    (buffer-string)))

(defun dictate--list-microphones ()
  "Return the microphones that can be recorded from, as (NAME . ARGUMENT).
On GNU/Linux these are PulseAudio (or PipeWire) sources, where ARGUMENT
is the source name; on Windows DirectShow devices, where ARGUMENT is the
alternative name."
  (pcase system-type
    ('windows-nt
     (dictate--parse-dshow-devices
      (dictate--call (dictate--ffmpeg) "-hide_banner" "-list_devices" "true"
                     "-f" "dshow" "-i" "dummy")))
    ('darwin
     (user-error "Dictate: set `dictate-microphone' to an AVFoundation audio index"))
    (_
     (unless (executable-find "pactl")
       (user-error "Dictate: pactl not found; set `dictate-microphone' to a PulseAudio source"))
     (dictate--parse-pulse-sources (dictate--call "pactl" "list" "sources")))))

(defun dictate--device-argument (device)
  "Return the name to give ffmpeg for DEVICE, a (NAME . ALTERNATIVE-NAME).
Names with letters outside ASCII can be garbled on the way to ffmpeg,
so the alternative name is used for those."
  (if (or (string-match-p "\\`[[:ascii:]]*\\'" (car device))
          (null (cdr device)))
      (car device)
    (cdr device)))

;;;###autoload
(defun dictate-select-microphone ()
  "Pick the microphone to dictate with, for this session.
Use \\[customize-variable] `dictate-microphone' to keep the choice."
  (interactive)
  (let* ((devices (or (dictate--list-microphones)
                      (user-error "Dictate: no microphone found")))
         (name (completing-read "Microphone: " (mapcar #'car devices) nil t)))
    (setq dictate-microphone
          (if (eq system-type 'windows-nt)
              (dictate--device-argument (assoc name devices))
            (cdr (assoc name devices))))
    (message "Dictate: using %s (add (setq dictate-microphone %S) to your init file to keep it)"
             name dictate-microphone)))

(defun dictate--input-arguments ()
  "Return the ffmpeg arguments that select the microphone."
  (or dictate-input-args
      (pcase system-type
        ('windows-nt
         (list "-f" "dshow" "-i"
               (concat "audio="
                       (or dictate-microphone
                           (let ((device (car (dictate--list-microphones))))
                             (unless device
                               (user-error "Dictate: ffmpeg found no microphone"))
                             (dictate--device-argument device))))))
        ('darwin
         (list "-f" "avfoundation" "-i" (concat ":" (or dictate-microphone "0"))))
        (_ (list "-f" "pulse" "-i" (or dictate-microphone "default"))))))

;;;; Recording

;; ffmpeg sends the samples (16 kHz, mono, 16 bit) to Emacs through a
;; pipe.  In live mode Emacs measures how loud each 20 ms frame is, and
;; a pause after speech ends a phrase, which is transcribed while you
;; go on talking.  Otherwise everything is kept until you stop.

(defconst dictate--frame-bytes 640
  "Bytes in one 20 ms frame of 16 kHz 16 bit samples.")

(defconst dictate--frames-per-second 50
  "Frames in one second.")

(defconst dictate--noise-window 5
  "Seconds of recent sound used to estimate the background noise.")

(defconst dictate--noise-percentile 0.2
  "Fraction of recent frames assumed to be background noise or quieter.")

(defun dictate--start (&optional meeting)
  "Start recording at point.
With MEETING, record `dictate-meeting-input-args' phrase by phrase."
  (let* ((ffmpeg (dictate--ffmpeg))
         (_ (dictate--program))
         (_ (dictate--model))
         (input (if meeting dictate-meeting-input-args (dictate--input-arguments)))
         (log (get-buffer-create " *dictate-ffmpeg*"))
         (session (dictate--session-create
                   :marker (copy-marker (point))
                   :live (or meeting dictate-live)
                   :meeting meeting
                   :language dictate-language
                   :start (and meeting dictate-meeting-speakers (copy-marker (point)))
                   :audio (and meeting dictate-meeting-speakers
                               (make-temp-file
                                (expand-file-name "meeting-" (dictate--audio-directory))
                                nil ".raw")))))
    (with-current-buffer log (erase-buffer))
    (setf (dictate--session-process session)
          (make-process
           :name "dictate-record"
           :command (append (list ffmpeg "-hide_banner" "-loglevel" "error"
                                  "-nostats")
                            input
                            (list "-t" (number-to-string
                                        (if meeting dictate-meeting-max-seconds
                                          dictate-max-seconds))
                                  "-ac" "1" "-ar" "16000")
                            (when (and dictate-audio-filter
                                       (not (string-empty-p dictate-audio-filter))
                                       (not meeting))
                              (list "-af" dictate-audio-filter))
                            (list "-f" "s16le" "-"))
           :connection-type 'pipe
           :coding 'no-conversion
           :noquery t
           :stderr log
           :filter (lambda (_process string) (dictate--receive session string))
           :sentinel (lambda (process _event)
                       (unless (process-live-p process)
                         (dictate--recording-ended session)))))
    (setq dictate--recording session
          dictate--last-session session)
    ;; Load the model while you start talking; a server that failed
    ;; before gets another chance.
    (dictate--server-reset-failure)
    (dictate--server-ensure)
    (dictate--update-mode-line)
    (if meeting
        (message "Dictate: transcribing the meeting; %s stops"
                 (substitute-command-keys "\\[dictate-meeting]"))
      (message "Dictate: speak now%s; %s stops"
               (if dictate-live ", the text comes after each pause" "")
               (substitute-command-keys "\\[dictate-toggle]")))))

(defun dictate--stop (&optional cancel)
  "Ask ffmpeg to stop recording.
With CANCEL, throw away what was not typed yet."
  (let* ((session dictate--recording)
         (process (dictate--session-process session)))
    (setf (dictate--session-stopping session) t)
    (when cancel
      (setf (dictate--session-cancelled session) t))
    (dictate--update-mode-line)
    (when (process-live-p process)
      ;; ffmpeg stops cleanly when it reads q, also from a pipe on Windows.
      (ignore-errors (process-send-string process "q"))
      (run-at-time dictate-stop-timeout nil
                   (lambda ()
                     (when (process-live-p process)
                       (delete-process process)))))))

(defun dictate--receive (session string)
  "Take the samples in STRING, sent by ffmpeg for SESSION."
  (when (multibyte-string-p string)
    (setq string (string-to-unibyte string)))
  (when (dictate--session-audio session)
    (push string (dictate--session-unsaved session))
    (when (> (cl-incf (dictate--session-unsaved-bytes session) (length string))
             (* 10 32000))                ; every 10 seconds
      (dictate--save-audio session)))
  (if (not (dictate--session-live session))
      (push string (dictate--session-chunks session))
    (let* ((data (concat (dictate--session-pending session) string))
           (n (length data))
           (i 0)
           (was-speaking (dictate--session-frames session)))
      (while (<= (+ i dictate--frame-bytes) n)
        (dictate--frame session (substring data i (+ i dictate--frame-bytes)))
        (setq i (+ i dictate--frame-bytes)))
      (setf (dictate--session-pending session) (substring data i))
      (when (or dictate-live-show-level
                (not (eq (not was-speaking)
                         (not (dictate--session-frames session)))))
        (force-mode-line-update t)))))

(defun dictate--frame-level (frame)
  "Return the mean loudness of the 16 bit samples in FRAME."
  (let ((sum 0) (i 0) (n (length frame)))
    (while (< i n)
      (let ((v (logior (aref frame i) (ash (aref frame (1+ i)) 8))))
        (setq sum (+ sum (abs (if (>= v 32768) (- v 65536) v)))))
      (setq i (+ i 2)))
    (/ sum (max 1 (/ n 2)))))

(defun dictate--threshold (session)
  "Return the level above which a frame counts as speech in SESSION."
  (max dictate-live-min-level
       (* dictate-live-sensitivity (or (dictate--session-floor session) 0))))

(defun dictate--update-floor (session level)
  "Add LEVEL to SESSION's recent levels and re-estimate the noise floor.
The floor is a low percentile of the last few seconds, not the
quietest frame, so hiss that rises and falls is not taken for speech
each time it rises."
  (let ((max (* dictate--noise-window dictate--frames-per-second))
        (count (1+ (dictate--session-levels-count session))))
    (push level (dictate--session-levels session))
    (when (> count (+ max 25))
      (setf (dictate--session-levels session)
            (seq-take (dictate--session-levels session) max))
      (setq count max))
    (setf (dictate--session-levels-count session) count)
    ;; Sorting a few hundred numbers is cheap, but there is no need to
    ;; do it for every frame once the estimate has settled.
    (when (or (< count 50) (= (% count 10) 0))
      (let ((sorted (sort (copy-sequence (dictate--session-levels session)) #'<)))
        (setf (dictate--session-floor session)
              (float (nth (floor (* dictate--noise-percentile (1- count)))
                          sorted)))))))

(defun dictate--frame (session frame)
  "Add FRAME to SESSION, ending the phrase after a long enough pause."
  (dictate--update-floor session (dictate--frame-level frame))
  (let* ((fps dictate--frames-per-second)
         (level (car (dictate--session-levels session)))
         (speech (> level (dictate--threshold session)))
         (quiet (dictate--session-quiet session)))
    (setf (dictate--session-level session) level
          (dictate--session-quiet session)
          (cond (speech 0) (quiet (1+ quiet))))
    ;; Keep everything since the last phrase, in case no pause is ever
    ;; heard; see `dictate--recording-ended'.
    (push frame (dictate--session-since session))
    (let ((max (* fps dictate-live-max-phrase)))
      (when (> (cl-incf (dictate--session-since-count session)) (+ 50 max))
        (setf (dictate--session-since session)
              (seq-take (dictate--session-since session) max)
              (dictate--session-since-count session) max)))
    (cond
     ((dictate--session-frames session)
      (push frame (dictate--session-frames session))
      (cl-incf (dictate--session-count session))
      (if speech
          (progn (cl-incf (dictate--session-speech session))
                 (setf (dictate--session-silence session) 0))
        (cl-incf (dictate--session-silence session)))
      (let ((count (dictate--session-count session))
            (silence (dictate--session-silence session))
            (max (* fps dictate-live-max-phrase)))
        ;; End the phrase after a pause; when it gets long, take a
        ;; shorter pause; and never let it grow past the maximum.
        (when (or (>= silence (* fps dictate-live-pause))
                  (and (>= count (* 0.8 max)) (>= silence (/ fps 4)))
                  (>= count max))
          (dictate--end-phrase session))))
     (speech
      ;; A phrase starts.  How long the quiet before it was tells
      ;; whether it goes on with the sentence before.
      (setf (dictate--session-gap session) (and quiet (/ quiet (float fps)))
            (dictate--session-frames session)
            (cons frame (dictate--session-preroll session))
            (dictate--session-count session)
            (1+ (length (dictate--session-preroll session)))
            (dictate--session-speech session) 1
            (dictate--session-silence session) 0
            (dictate--session-preroll session) nil))
     (t
      ;; Keep a quarter second before speech starts, so the first
      ;; sound of the first word is not cut off.
      (push frame (dictate--session-preroll session))
      (when (> (length (dictate--session-preroll session)) (/ fps 4))
        (setf (dictate--session-preroll session)
              (butlast (dictate--session-preroll session))))))))

(defun dictate--end-phrase (session)
  "Queue SESSION's current phrase for transcription, unless it was only a noise."
  (let ((frames (dictate--session-frames session))
        (speech (dictate--session-speech session)))
    (setf (dictate--session-frames session) nil
          (dictate--session-count session) 0
          (dictate--session-speech session) 0
          (dictate--session-silence session) 0)
    (when (and frames
               (>= speech (* dictate-live-min-speech dictate--frames-per-second)))
      ;; Send everything since the last phrase, not just this phrase's
      ;; frames: speech too quiet to count as speech (a soft word, or a
      ;; mic so loud that its hiss raises the bar) is then never lost.
      ;; Only a long stretch of quiet before the phrase is left out.
      (let* ((keep (min (dictate--session-since-count session)
                        (+ (length frames)
                           (* dictate-live-max-gap dictate--frames-per-second))))
             (audio (seq-take (dictate--session-since session) keep)))
        (setf (dictate--session-sent session) t
              (dictate--session-since session) nil
              (dictate--session-since-count session) 0)
        (dictate--enqueue session (apply #'concat (nreverse audio))
                          (dictate--session-gap session))))))

(defun dictate--recording-ended (session)
  "Finish SESSION after ffmpeg ended."
  (when (eq dictate--recording session)
    (setq dictate--recording nil))
  (setf (dictate--session-done session) t)
  (cond
   ((dictate--session-cancelled session)
    (setf (dictate--session-queue session) nil)
    (message "Dictate: cancelled"))
   ((dictate--session-live session)
    (dictate--end-phrase session)
    ;; Nothing was ever taken for speech (a very quiet voice, or noise
    ;; louder than speech): send what was recorded, rather than nothing.
    (unless (or (dictate--session-sent session)
                (< (dictate--session-since-count session)
                   dictate--frames-per-second))
      (setf (dictate--session-sent session) t)
      (dictate--enqueue session (apply #'concat (nreverse (dictate--session-since session))))
      (setf (dictate--session-since session) nil)))
   (t
    (let ((data (apply #'concat (nreverse (dictate--session-chunks session)))))
      (setf (dictate--session-chunks session) nil)
      (if (< (length data) 3200)          ; under a tenth of a second
          (let ((log (with-current-buffer (get-buffer-create " *dictate-ffmpeg*")
                       (string-trim (buffer-string)))))
            (message "Dictate: nothing was recorded%s"
                     (if (string-empty-p log) "" (concat ": " log))))
        (unless (dictate--session-stopping session)
          (message "Dictate: recording stopped after %d seconds"
                   dictate-max-seconds))
        (dictate--enqueue session data)))))
  (dictate--update-mode-line)
  (dictate--next session))

;;;; WAV files

(defun dictate--little-endian (value bytes)
  "Return VALUE as a unibyte string of BYTES bytes, least significant first."
  (apply #'unibyte-string
         (mapcar (lambda (i) (logand (ash value (* -8 i)) 255))
                 (number-sequence 0 (1- bytes)))))

(defun dictate--wav-header (data-bytes)
  "Return a WAV header for DATA-BYTES of 16 kHz mono 16 bit audio."
  (concat "RIFF" (dictate--little-endian (+ 36 data-bytes) 4)
          "WAVE" "fmt " (dictate--little-endian 16 4)
          (dictate--little-endian 1 2)      ; PCM
          (dictate--little-endian 1 2)      ; mono
          (dictate--little-endian 16000 4)  ; sample rate
          (dictate--little-endian 32000 4)  ; bytes per second
          (dictate--little-endian 2 2)      ; bytes per sample
          (dictate--little-endian 16 2)     ; bits per sample
          "data" (dictate--little-endian data-bytes 4)))

(defun dictate--write-wav (data wav)
  "Write the 16 kHz mono 16 bit samples in DATA as the WAV file WAV."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert data)
    (when (= (% (buffer-size) 2) 1)
      (delete-region (1- (point-max)) (point-max)))
    (goto-char (point-min))
    (insert (dictate--wav-header (buffer-size)))
    (let ((coding-system-for-write 'no-conversion))
      (write-region nil nil wav nil 'silent))))

(defun dictate--clean-up-p ()
  "Return non-nil when corrections, fillers and vocabulary apply.
See `dictate-use-corrections'."
  dictate-use-corrections)

(defun dictate--vocabulary ()
  "Return the phrases the recognizer should favour.
They are `dictate-vocabulary' and, with
`dictate-vocabulary-from-corrections', what the corrections write;
none when `dictate-use-corrections' is off."
  (when (dictate--clean-up-p)
    (delete-dups
     (append dictate-vocabulary
             (when dictate-vocabulary-from-corrections
               (seq-filter (lambda (meant) (string-match-p "[[:alpha:]]" meant))
                           (mapcar #'cdr (append dictate-corrections
                                                 (dictate--learned-corrections)))))))))

(defun dictate--enqueue (session data &optional gap)
  "Save DATA as a WAV file and queue it for transcription in SESSION.
GAP is the seconds of quiet before it, or nil when unknown."
  (let ((wav (make-temp-file "dictate-" nil ".wav")))
    (dictate--write-wav data wav)
    (when dictate-keep-audio
      (make-directory dictate-directory t)
      (copy-file wav (expand-file-name "last.wav" dictate-directory) t))
    ;; The language is the one when the phrase was said, so switching
    ;; language while earlier phrases wait does not change them.
    (setf (dictate--session-queue session)
          (append (dictate--session-queue session)
                  (list (list :wav wav :gap gap :language dictate-language))))
    (dictate--next session)))

;;;; Transcribing

(defun dictate--arguments (wav)
  "Return the nemo-speech arguments that transcribe WAV to stdout."
  (append (list "transcribe" wav "--model" (dictate--model) "--no-warmup")
          (when dictate-language (list "--language" dictate-language))
          (when (eq dictate-punctuation 'spoken) (list "--no-punctuation"))
          (when dictate-device (list "--device" dictate-device))
          (mapcan (lambda (phrase) (list "--speech-context" phrase))
                  (dictate--vocabulary))
          dictate-extra-args))

(defun dictate--diarize-arguments ()
  "Return the nemo-speech arguments that label who speaks."
  (cons "--diarize"
        (when dictate-diarization-model
          (list "--diar-model" dictate-diarization-model))))

(defun dictate--next (session)
  "Transcribe the next phrase queued in SESSION, unless one is running.
Phrases are transcribed one at a time, so they are typed in order."
  (unless (dictate--session-busy session)
    (let ((item (pop (dictate--session-queue session))))
      (cond
       (item
        (setf (dictate--session-busy session) t)
        (let ((dictate-language (plist-get item :language)))
          (dictate--transcribe
           (plist-get item :wav)
           (lambda (text)
             (setf (dictate--session-busy session) nil)
             (if (dictate--session-cancelled session)
                 (ignore-errors (delete-file (plist-get item :wav)))
               (dictate--type-phrase (dictate--process-text text) session item))
             (dictate--next session)))))
       ((dictate--session-done session)
        (when (dictate--session-audio session)
          (dictate--label-speakers session))
        (set-marker (dictate--session-marker session) nil))))))

;;;; Who spoke, in a meeting

(defun dictate--meeting-text (session)
  "Return the text typed so far in SESSION's meeting, or nil."
  (let ((start (dictate--session-start session))
        (end (dictate--session-marker session)))
    (when (and (marker-buffer start) (marker-buffer end))
      (with-current-buffer (marker-buffer start)
        (buffer-substring-no-properties start end)))))

(defun dictate--check-meeting-text (session)
  "Note whether the meeting's text in SESSION was changed by hand."
  (when (and (dictate--session-start session)
             (not (equal (dictate--meeting-text session)
                         (or (dictate--session-typed session) ""))))
    (setf (dictate--session-edited session) t)))

(defun dictate--save-audio (session)
  "Add the samples SESSION has not written yet to its recording."
  (when-let* ((chunks (dictate--session-unsaved session)))
    (let ((coding-system-for-write 'no-conversion))
      (write-region (apply #'concat (nreverse chunks)) nil
                    (dictate--session-audio session) t 'silent))
    (setf (dictate--session-unsaved session) nil
          (dictate--session-unsaved-bytes session) 0)))

(defun dictate--label-speakers (session)
  "Transcribe SESSION's whole meeting again, with who speaks.
The result replaces the text typed during the meeting, unless that
was changed in the meantime: then it goes after it."
  (let* ((raw (dictate--session-audio session))
         (start (dictate--session-start session))
         (end (copy-marker (dictate--session-marker session) t))
         (buffer (marker-buffer start))
         (edited (progn (dictate--check-meeting-text session)
                        (dictate--session-edited session)))
         (wav (concat (file-name-sans-extension raw) ".wav"))
         (txt (concat (file-name-sans-extension raw) ".txt"))
         (finish
          (lambda (failure)
            (dolist (f (list raw wav txt)) (ignore-errors (delete-file f)))
            (set-marker start nil)
            (set-marker end nil)
            (setq dictate--jobs (max 0 (1- dictate--jobs)))
            (dictate--update-mode-line)
            (when failure
              (message "Dictate: could not label the speakers: %s" failure)))))
    (dictate--save-audio session)
    (setf (dictate--session-audio session) nil)
    (if (or (dictate--session-cancelled session)
            (not (buffer-live-p buffer))
            (< (or (file-attribute-size (file-attributes raw)) 0) 32000))
        (progn (cl-incf dictate--jobs) (funcall finish nil))
      (cl-incf dictate--jobs)
      (dictate--update-mode-line)
      (message "Dictate: the meeting is typed; now labelling who spoke…")
      (let ((arguments (let ((dictate-punctuation 'model)
                             (dictate-language (dictate--session-language session)))
                         (append (dictate--arguments wav)
                                 (dictate--diarize-arguments)
                                 (list "--format" "text" "--output" txt)))))
        (dictate--run
         "dictate-convert"
         (list (dictate--ffmpeg) "-hide_banner" "-loglevel" "error" "-nostdin" "-y"
               "-f" "s16le" "-ar" "16000" "-ac" "1" "-i" raw wav)
         (lambda (failure)
           (if failure
               (funcall finish (concat "ffmpeg: " failure))
             (dictate--run
              "dictate-speakers" (cons (dictate--program) arguments)
              (lambda (failure)
                (unless (or failure (file-exists-p txt))
                  (setq failure "nemo-speech wrote no transcript"))
                (unless failure
                  (dictate--correct-transcript txt)
                  (let ((text (with-temp-buffer
                                (let ((coding-system-for-read 'utf-8))
                                  (insert-file-contents txt))
                                (string-trim (buffer-string)))))
                    (if (not (buffer-live-p buffer))
                        (progn (kill-new text)
                               (message "Dictate: the note was closed; the labelled transcript is in the kill ring"))
                      (with-current-buffer buffer
                        (save-excursion
                          ;; The session's marker is gone by now: compare to END.
                          (if (and (not edited)
                                   (equal (buffer-substring-no-properties start end)
                                          (or (dictate--session-typed session) "")))
                              ;; Keep the space or line typed before it.
                              (progn (goto-char start)
                                     (skip-chars-forward " \t\n" end)
                                     (delete-region (point) end)
                                     (insert text))
                            (goto-char end)
                            (insert "\n\n" text))))
                      (message "Dictate: speakers labelled"))))
                (funcall finish failure))))))))))

(defun dictate--transcribe (wav callback)
  "Turn WAV into text and call CALLBACK with the text.
CALLBACK gets nil when nemo-speech fails.  WAV is left for the caller.
The speech server of `dictate-server' transcribes it when it is ready;
otherwise, or when it fails, nemo-speech runs for this phrase alone."
  (if (not (dictate--server-ready-p))
      (progn (dictate--server-ensure)
             (dictate--transcribe-alone wav callback))
    (cl-incf dictate--jobs)
    (dictate--update-mode-line)
    ;; The settings may be bound only while the phrase is sent.
    (let ((language dictate-language)
          (clean dictate-use-corrections)
          (punctuation dictate-punctuation))
      (dictate--server-transcribe
       wav
       (lambda (text)
         (setq dictate--jobs (max 0 (1- dictate--jobs)))
         (dictate--update-mode-line)
         (if (eq text 'fallback)
             (let ((dictate-language language)
                   (dictate-use-corrections clean)
                   (dictate-punctuation punctuation))
               (dictate--transcribe-alone wav callback))
           (funcall callback text)))))))

(defun dictate--transcribe-alone (wav callback)
  "Run nemo-speech to turn WAV into text, and call CALLBACK with the text.
CALLBACK gets nil when nemo-speech fails."
  (let ((out (generate-new-buffer " *dictate-out*"))
        (err (generate-new-buffer " *dictate-err*")))
    (cl-incf dictate--jobs)
    (dictate--update-mode-line)
    (make-process
     :name "dictate-transcribe"
     :buffer out
     :command (cons (dictate--program) (dictate--arguments wav))
     :stderr err
     :connection-type 'pipe
     :coding 'utf-8
     :noquery t
     :sentinel
     (lambda (process _event)
       (unless (process-live-p process)
         (setq dictate--jobs (max 0 (1- dictate--jobs)))
         (dictate--update-mode-line)
         (let ((text nil))
           (unwind-protect
               ;; nemo-speech prints the text on stdout, its log on stderr.
               (if (zerop (process-exit-status process))
                   (setq text (dictate--clean (with-current-buffer out (buffer-string))))
                 (message "Dictate: nemo-speech failed: %s"
                          (dictate--tail (if (buffer-live-p err) err out))))
             (kill-buffer out)
             (when (buffer-live-p err)
               (when-let* ((p (get-buffer-process err))) (delete-process p))
               (kill-buffer err)))
           (funcall callback text)))))))

(defun dictate--tail (buffer)
  "Return the last few lines of BUFFER, on one line."
  (with-current-buffer buffer
    (string-trim
     (replace-regexp-in-string
      "[ \t\n]+" " "
      (buffer-substring (max (point-min) (- (point-max) 300)) (point-max))))))

(defun dictate--clean (text)
  "Return the recognized TEXT on one line, without sound notes like [noise].
In `spoken' punctuation the pronoun i is written I."
  (let ((s (string-trim
            (replace-regexp-in-string
             "[ \t\n\r]+" " " (replace-regexp-in-string "\\[[^]\n]*\\]" " " text)))))
    (cond
     ;; Only noises in brackets: nothing was said.
     ((string-match-p "\\`\\(?:([^)]*)\\|\\*[^*]*\\*\\| \\)*\\'" s) "")
     ((eq dictate-punctuation 'spoken)
      (let ((case-fold-search nil))
        (replace-regexp-in-string "\\bi\\('\\(?:m\\|ll\\|ve\\|d\\)\\)?\\b" "I\\1" s t)))
     (t s))))

;;;; Speech server

;; nemo-speech loads the model each time it runs, which takes most of a
;; second.  With `dictate-server', it runs once as a server that keeps
;; the model loaded, and each phrase is sent to it with curl.  The
;; server listens on 127.0.0.1 and wants a key that only this Emacs
;; knows; the key is in a file only you can read, never on a command
;; line, where other users could see it.

(cl-defstruct (dictate--server (:constructor dictate--server-create))
  "The running speech server."
  process      ; nemo-speech serve
  config       ; what it was started with, see `dictate--server-wanted'
  file         ; its configuration file, holding the key
  ready        ; non-nil once it answered
  poll         ; timer asking whether it is ready
  checking     ; non-nil while a readiness check runs
  deadline)    ; when to give up waiting for it

(defvar dictate--server nil
  "The speech server, or nil.")

(defvar dictate--server-failure nil
  "Why the speech server failed, or nil.
While set, phrases are transcribed without it, until you dictate again.")

(defvar dictate--server-idle-timer nil
  "Timer that stops the speech server when you stop dictating.")

(defvar dictate--server-key nil
  "The key the speech server wants, made once per Emacs.")

(defconst dictate--server-start-seconds 60
  "Seconds to wait for the speech server to answer after it starts.")

(defun dictate--server-key ()
  "Return the key the speech server wants."
  (or dictate--server-key
      (setq dictate--server-key
            (substring (secure-hash 'sha256 (format "%s %s %s %s"
                                                    (random t) (random)
                                                    (current-time) (emacs-pid)))
                       0 32))))

(defun dictate--server-wanted ()
  "Return what the speech server is started with, to see when it changed."
  (list (dictate--program t) (dictate--model t) dictate-device dictate-server-port))

(defun dictate--server-url (path)
  "Return the address of PATH on the speech server."
  (format "http://127.0.0.1:%d%s" dictate-server-port path))

(defun dictate--server-ready-p ()
  "Return non-nil when phrases can be sent to the speech server."
  (and dictate-server
       (not dictate--server-failure)
       dictate--server
       (dictate--server-ready dictate--server)
       (process-live-p (dictate--server-process dictate--server))
       (equal (dictate--server-config dictate--server) (dictate--server-wanted))))

(defun dictate--server-state ()
  "Return the state of the speech server.
That is `disabled', `failed', `ready', `starting' or `off'."
  (cond ((not dictate-server) 'disabled)
        (dictate--server-failure 'failed)
        ((dictate--server-ready-p) 'ready)
        ((and dictate--server
              (process-live-p (dictate--server-process dictate--server))
              (equal (dictate--server-config dictate--server) (dictate--server-wanted)))
         'starting)
        (t 'off)))

(defun dictate--server-ensure ()
  "Start the speech server unless it runs, failed, or is turned off.
A server started with another program, model, device or port is
stopped and started again.  This returns at once; phrases go to the
server once it answers."
  (when (and dictate-server (not dictate--server-failure))
    (let ((config (dictate--server-wanted)))
      (unless (and dictate--server
                   (process-live-p (dictate--server-process dictate--server))
                   (equal (dictate--server-config dictate--server) config))
        (dictate--server-stop-process)
        (cond
         ((not (executable-find "curl"))
          (dictate--server-fail "curl not found"))
         ((not (and (nth 0 config) (nth 1 config))))
         ;; Another program, or a server left over from an Emacs that
         ;; was killed, would answer in its place: send it nothing.
         ((dictate--server-port-taken-p)
          (dictate--server-fail
           (format "port %d is in use by another program; set dictate-server-port"
                   dictate-server-port)))
         (t (dictate--server-launch config)))))))

(defun dictate--server-port-taken-p ()
  "Return non-nil when something listens on `dictate-server-port'."
  ;; curl exits with 7 when nothing listens there.
  (/= 7 (call-process (executable-find "curl") nil nil nil
                      "-s" "-o" null-device "--max-time" "1"
                      (dictate--server-url "/health"))))

(defun dictate--server-launch (config)
  "Start nemo-speech serve with CONFIG, from `dictate--server-wanted'."
  (let* ((prefix (expand-file-name "server-" (dictate--audio-directory)))
         (file (with-file-modes #o600
                 (make-temp-file prefix nil ".yaml"
                                 (format "http:\n  api-key: %s\n" (dictate--server-key)))))
         (log (get-buffer-create " *dictate-server*"))
         (server (dictate--server-create
                  :config config :file file
                  :deadline (+ (float-time) dictate--server-start-seconds))))
    (with-current-buffer log (erase-buffer))
    (setf (dictate--server-process server)
          (make-process
           :name "dictate-server"
           :buffer log
           :command (append (list (nth 0 config) "serve"
                                  "--host" "127.0.0.1"
                                  "--port" (number-to-string (nth 3 config))
                                  "--asr-model" (nth 1 config)
                                  "--no-ui" "--config" file)
                            (when (nth 2 config) (list "--device" (nth 2 config))))
           :connection-type 'pipe
           :noquery t
           :sentinel (lambda (process _event)
                       (unless (process-live-p process)
                         (when (eq dictate--server server)
                           (let ((tail (dictate--tail log)))
                             (dictate--server-fail
                              (if (string-empty-p tail) "it stopped"
                                (concat "it stopped: " tail)))))))))
    (setf (dictate--server-poll server)
          (run-at-time 0.3 0.3 #'dictate--server-check server))
    (setq dictate--server server)))

(defun dictate--server-check (server)
  "Ask SERVER whether it is ready, unless a question is still open."
  (cond
   ((not (eq dictate--server server))
    (cancel-timer (dictate--server-poll server)))
   ((> (float-time) (dictate--server-deadline server))
    (dictate--server-fail (format "no answer within %d seconds"
                                  dictate--server-start-seconds)))
   ((not (dictate--server-checking server))
    (setf (dictate--server-checking server) t)
    (let ((out (generate-new-buffer " *dictate-server-check*")))
      (make-process
       :name "dictate-server-check"
       :buffer out
       :command (list (executable-find "curl") "-s" "-o" "/dev/null"
                      "-w" "%{http_code}" "--max-time" "2"
                      (dictate--server-url "/health"))
       :connection-type 'pipe
       :noquery t
       :sentinel
       (lambda (process _event)
         (unless (process-live-p process)
           (setf (dictate--server-checking server) nil)
           (when (and (eq dictate--server server)
                      (equal (with-current-buffer out (buffer-string)) "200"))
             (cancel-timer (dictate--server-poll server))
             (setf (dictate--server-ready server) t)
             (dictate--server-touch))
           (kill-buffer out))))))))

(defun dictate--server-arguments (wav)
  "Return the curl arguments that send WAV to the speech server.
The key is not among them: curl reads it from its input."
  (append (list "-sS" "-K" "-" "--max-time" "120"
                "-w" "\n%{http_code}"
                "-F" (format "file=@\"%s\";type=audio/wav"
                             (replace-regexp-in-string "[\"\\]" "\\\\\\&" wav))
                "--form-string" "response_format=text")
          (when dictate-language
            (list "--form-string" (concat "language=" dictate-language)))
          (when (eq dictate-punctuation 'spoken)
            (list "--form-string" "automatic_punctuation=false"))
          (when-let* ((phrases (dictate--vocabulary)))
            (list "--form-string"
                  (concat "speech_contexts="
                          (json-encode (vector `((phrases . ,(vconcat phrases))))))))
          (list (dictate--server-url "/v1/audio/transcriptions"))))

(defun dictate--server-transcribe (wav callback)
  "Send WAV to the speech server, and call CALLBACK with the text.
When that fails, the server is stopped until you dictate again, and
CALLBACK gets the symbol `fallback' instead.  A server that was stopped
or replaced meanwhile is not taken to have failed."
  (let ((out (generate-new-buffer " *dictate-out*"))
        (err (generate-new-buffer " *dictate-err*"))
        (server dictate--server))
    (let ((process
           (make-process
            :name "dictate-send"
            :buffer out
            :command (cons (executable-find "curl") (dictate--server-arguments wav))
            :stderr err
            :connection-type 'pipe
            :coding 'utf-8
            :noquery t
            :sentinel
            (lambda (process _event)
              (unless (process-live-p process)
                (let* ((answer (with-current-buffer out (buffer-string)))
                       (status (and (string-match "\n?\\([0-9]+\\)\\'" answer)
                                    (match-string 1 answer)))
                       (body (if status (substring answer 0 (match-beginning 0))
                               answer))
                       (text
                        (if (and (zerop (process-exit-status process))
                                 (equal status "200"))
                            (progn (dictate--server-touch)
                                   (dictate--clean body))
                          (when (eq dictate--server server)
                            (dictate--server-fail
                             (cond ((not (zerop (process-exit-status process)))
                                    (concat "curl: " (dictate--tail err)))
                                   (t (format "it answered %s: %s" status
                                              (string-trim body))))))
                          'fallback)))
                  (kill-buffer out)
                  (when (buffer-live-p err)
                    (when-let* ((p (get-buffer-process err))) (delete-process p))
                    (kill-buffer err))
                  (funcall callback text)))))))
      (process-send-string
       process (format "header = \"Authorization: Bearer %s\"\n" (dictate--server-key)))
      (process-send-eof process))))

(defun dictate--server-touch ()
  "Put off stopping the speech server for `dictate-server-idle-minutes'."
  (when (timerp dictate--server-idle-timer)
    (cancel-timer dictate--server-idle-timer))
  (setq dictate--server-idle-timer
        (and (numberp dictate-server-idle-minutes)
             (run-at-time (* 60 dictate-server-idle-minutes) nil
                          #'dictate--server-idle))))

(defun dictate--server-idle ()
  "Stop the speech server, unless you are dictating or a phrase is out."
  (if (or dictate--recording (> dictate--jobs 0))
      (dictate--server-touch)
    (dictate-server-stop)))

(defun dictate--server-stop-process ()
  "Stop the speech server and remove its file."
  (when-let* ((server dictate--server))
    (setq dictate--server nil)
    (when (timerp (dictate--server-poll server))
      (cancel-timer (dictate--server-poll server)))
    (when (process-live-p (dictate--server-process server))
      (delete-process (dictate--server-process server)))
    (ignore-errors (delete-file (dictate--server-file server)))))

(defun dictate--server-fail (reason)
  "Stop the speech server, which failed for REASON, until you dictate again."
  (unless dictate--server-failure
    (message "Dictate: speech server unavailable (%s); transcribing without it"
             reason))
  (setq dictate--server-failure reason)
  (dictate--server-stop-process))

(defun dictate--server-reset-failure ()
  "Let the speech server be tried again after it failed."
  (setq dictate--server-failure nil))

;;;###autoload
(defun dictate-server-stop ()
  "Stop the speech server, freeing the memory the model holds.
It starts again when you dictate."
  (interactive)
  (let ((running dictate--server))
    (dictate--server-stop-process)
    (when (timerp dictate--server-idle-timer)
      (cancel-timer dictate--server-idle-timer))
    (setq dictate--server-idle-timer nil)
    (when (called-interactively-p 'interactive)
      (message (if running "Dictate: speech server stopped"
                 "Dictate: the speech server was not running")))))

(add-hook 'kill-emacs-hook #'dictate-server-stop)

;;;; Corrections

(defvar dictate--file-corrections nil
  "Corrections read from `dictate-corrections-file', as (FILE TIME . LIST).")

(defun dictate--learned-corrections ()
  "Return the corrections kept in `dictate-corrections-file'.
The file is read again only when it changed."
  (let* ((file (expand-file-name dictate-corrections-file))
         (time (file-attribute-modification-time (file-attributes file))))
    (when time
      (unless (and (equal (car dictate--file-corrections) file)
                   (equal (cadr dictate--file-corrections) time))
        (setq dictate--file-corrections
              (cons file
                    (cons time
                          (condition-case err
                              (with-temp-buffer
                                (insert-file-contents file)
                                (read (current-buffer)))
                            (error
                             (message "Dictate: cannot read %s: %s"
                                      file (error-message-string err))
                             nil))))))
      (cddr dictate--file-corrections))))

(defun dictate--write-corrections (corrections)
  "Write CORRECTIONS, a list of (HEARD . MEANT), to `dictate-corrections-file'."
  (let ((file (expand-file-name dictate-corrections-file)))
    (make-directory (file-name-directory file) t)
    (with-temp-file file
      (insert ";; Corrections learnt by M-x dictate-correct, as (HEARD . MEANT).\n")
      (let ((print-length nil) (print-level nil))
        (pp corrections (current-buffer))))
    (setq dictate--file-corrections nil)))

(defun dictate--correction-regexp (heard)
  "Return a regexp matching the words HEARD, also hyphenated."
  (concat "\\b" (mapconcat #'regexp-quote (split-string heard) "[- ]+") "\\b"))

(defun dictate--match-case (found meant)
  "Return MEANT with a capital when FOUND starts with one and MEANT has none.
An acronym such as ECG does not count: its capitals are not a sentence's."
  (let ((case-fold-search nil))
    (if (and (not (string-empty-p meant))
             (not (string-match-p "[[:upper:]]" meant))
             (string-match-p "\\`[[:upper:]]\\(?:[^[:upper:]]\\|\\'\\)" found))
        (concat (upcase (substring meant 0 1)) (substring meant 1))
      meant)))

(defun dictate--apply-corrections (text)
  "Return TEXT with `dictate-corrections' and the learnt corrections made."
  (let ((case-fold-search t))
    (dolist (c (append dictate-corrections (dictate--learned-corrections)))
      (setq text (replace-regexp-in-string
                  (dictate--correction-regexp (car c))
                  (lambda (found) (dictate--match-case found (cdr c)))
                  text t t)))
    ;; A correction to nothing ("um" . "") leaves a double space.
    (string-trim (replace-regexp-in-string "  +" " " text))))

(defun dictate--filler-at-p (start end)
  "Return non-nil when the filler word from START to END is one to drop.
Not when it is joined by a hyphen, or follows a number, as \"mm\" does."
  (and (not (eq (char-before start) ?-))
       (not (eq (char-after end) ?-))
       (not (save-excursion
              (goto-char start)
              (skip-chars-backward " \t")
              (memq (char-before) '(?0 ?1 ?2 ?3 ?4 ?5 ?6 ?7 ?8 ?9))))))

(defun dictate--remove-fillers (text)
  "Return TEXT without `dictate-filler-words' and the commas around them.
At the start of a sentence, the word after a filler takes its capital."
  (if (null dictate-filler-words)
      text
    (let ((filler (concat "\\b\\("
                          (regexp-opt (mapcan (lambda (w) (list (downcase w) (capitalize w)))
                                              (copy-sequence dictate-filler-words)))
                          "\\)\\b"))
          (case-fold-search nil))
      (with-temp-buffer
        (insert text)
        ;; At a sentence start: "Um, the patient" -> "The patient".
        (goto-char (point-min))
        (while (re-search-forward
                (concat "\\(?:\\`\\|[.?!][ \t]+\\)\\(" filler "[,.!?]?[ \t]*\\)")
                nil t)
          (when (dictate--filler-at-p (match-beginning 2) (match-end 2))
            (replace-match "" t t nil 1)
            (when (looking-at-p "[[:lower:]]")
              (upcase-region (point) (1+ (point))))))
        ;; Elsewhere: "is, uh, sharp" -> "is sharp".
        (goto-char (point-min))
        (while (re-search-forward (concat ",?[ \t]*" filler ",?") nil t)
          (when (dictate--filler-at-p (match-beginning 1) (match-end 1))
            (replace-match "" t t)))
        (string-trim (replace-regexp-in-string "  +" " " (buffer-string)))))))

(defun dictate--process-text (text)
  "Return TEXT without fillers, corrected, and passed through
`dictate-text-functions'.  Fillers and corrections are left alone when
`dictate-use-corrections' is off.  Return nil when TEXT is nil or a
function drops it."
  (when text
    (when (dictate--clean-up-p)
      (setq text (dictate--apply-corrections (dictate--remove-fillers text))))
    (let ((functions dictate-text-functions))
      (while (and functions text (not (string-empty-p text)))
        (setq text (funcall (pop functions) text))))
    text))

;;;; Typing

(defun dictate--read-only-p (session)
  "Return non-nil when SESSION's text cannot go into its buffer."
  (let ((buffer (marker-buffer (dictate--session-marker session))))
    (or (not (buffer-live-p buffer))
        (buffer-local-value 'buffer-read-only buffer))))

(defun dictate--insert (text session &optional gap)
  "Type TEXT, one transcribed phrase, for SESSION.
Spoken commands in TEXT (see `dictate-commands') are carried out.
GAP is the seconds of quiet before the phrase, or nil.  When the
buffer cannot be changed, the text goes to the kill ring.  The phrase
is one undo step."
  (let ((buffer (marker-buffer (dictate--session-marker session))))
    (when (buffer-live-p buffer)
      (with-current-buffer buffer (undo-boundary)))
    (unwind-protect
        (dictate--insert-1 text session gap)
      ;; A command may have moved where text goes to another buffer.
      (dolist (b (list buffer (marker-buffer (dictate--session-marker session))))
        (when (buffer-live-p b)
          (with-current-buffer b (undo-boundary)))))))

(defun dictate--insert-1 (text session gap)
  "Type TEXT for SESSION, GAP seconds after the phrase before.
See `dictate--insert'."
  (cond
   ((null text))                        ; nemo-speech failed and said so
   ((string-empty-p text)
    (unless (dictate--session-live session)
      (message "Dictate: heard nothing")))
   ;; In a meeting, "new line" or "stop dictating" is just something said.
   ((dictate--session-meeting session)
    (dictate--insert-text text session gap))
   (t
    (let ((first t))
      (dolist (item (dictate--parse-commands text))
        (cond ((stringp item)
               (dictate--insert-text item session (and first gap)))
              ((eq (car item) 'rest)
               (apply #'dictate--run-rest-command session (cdr item)))
              ((eq (car item) 'text)
               (apply #'dictate--run-text-command session (cdr item)))
              (t (dictate--run-command (cdr item) session)))
        (setq first nil))))))

(defun dictate--type-phrase (text session item)
  "Type TEXT, the transcript of the queued ITEM, for SESSION.
Then remember the phrase, with its audio, for `dictate-replay'."
  (dictate--check-meeting-text session)
  (dictate--desktop-check session)
  (let* ((marker (dictate--session-marker session))
         (start (and text (not (string-empty-p text))
                     (not (dictate--read-only-p session))
                     (copy-marker marker))))
    (dictate--insert text session (plist-get item :gap))
    (dictate--desktop-sync session)
    (when (dictate--session-start session)
      (setf (dictate--session-typed session) (dictate--meeting-text session)))
    (dictate--remember (plist-get item :wav) (plist-get item :language)
                       start
                       (and start (marker-buffer marker) (copy-marker marker)))))

(defun dictate--copy (string session)
  "Add STRING to the kill ring entry SESSION is building."
  (if (dictate--session-copied session)
      (kill-append string nil)
    (kill-new (string-trim-left string))
    (setf (dictate--session-copied session) t))
  (message "Dictate: copied, paste with C-y: %s" (current-kill 0 t)))

(defun dictate--put (string session)
  "Insert STRING as it is at SESSION's marker, and move the marker past it.
Point, in the buffer and in its windows, follows when it was at the
marker.  The text is remembered for `dictate-delete-last'.  Return
\(START . END) of the inserted text."
  (let* ((marker (dictate--session-marker session))
         (buffer (marker-buffer marker)))
    (with-current-buffer buffer
      (let ((windows (seq-filter (lambda (w) (= (window-point w) marker))
                                 (get-buffer-window-list buffer nil t)))
            (at-point (= (point) marker))
            (start (marker-position marker)))
        (save-excursion
          (goto-char marker)
          (insert string))
        (let ((end (+ start (length string))))
          (when at-point (goto-char end))
          (dolist (w windows) (set-window-point w end))
          (set-marker marker end)
          (push (cons (copy-marker start) (copy-marker end))
                (dictate--session-history session))
          (when (> (length (dictate--session-history session)) 50)
            (setf (dictate--session-history session)
                  (seq-take (dictate--session-history session) 50)))
          (cons start end))))))

(defun dictate--ordinary-capital-p (text)
  "Return non-nil when TEXT starts with a word that is capitalized only
because it starts a sentence: not I, and not an acronym like ECG."
  (let ((case-fold-search nil))
    (and (string-match-p "\\`[[:upper:]][[:lower:]]" text)
         (not (string-match-p "\\`I\\(?:'\\|\\b\\)" text)))))

(defun dictate--lower-first (text)
  "Return TEXT with its first letter in lower case."
  (concat (downcase (substring text 0 1)) (substring text 1)))

(defun dictate--join (text session gap)
  "Join TEXT to the phrase before it in SESSION, when it goes on the sentence.
The model ended the phrase before with a full stop.  It is taken back
when TEXT starts in lower case, or when GAP, the pause between the two,
was shorter than `dictate-sentence-pause'.  Return TEXT, its first
word in lower case when joined, unless it is I or an acronym."
  (let ((marker (dictate--session-marker session))
        (case-fold-search nil))
    (if (and (dictate--session-period session)
             (= (dictate--session-period session) marker)
             (eq (char-before marker) ?.)
             (or (string-match-p "\\`[[:lower:]]" text)
                 (and gap dictate-sentence-pause
                      (< gap dictate-sentence-pause)
                      (string-match-p "\\`[[:alnum:]]" text))))
        (progn
          (save-excursion
            (goto-char marker)
            (delete-char -1))
          (if (dictate--ordinary-capital-p text) (dictate--lower-first text) text))
      text)))

(defun dictate--fit (text before after spaced &optional next closing)
  "Return TEXT fitted between the text before and after point.
BEFORE is the last character before point on the same line that is
not a space or tab, or nil; AFTER is the character right after point,
or nil; SPACED is non-nil when whitespace or a line start precedes point.
NEXT is the first character after point on the same line that is not a
space or tab; it defaults to AFTER.  CLOSING is non-nil when BEFORE is
a straight quote that closes a quotation rather than opening one."
  (let ((s text)
        (case-fold-search nil)
        (next (or next after)))
    (unless (string-empty-p s)
      ;; A new line or a new sentence starts with a capital.
      (when (and (or (null before) (memq before '(?. ?? ?!)))
                 (string-match-p "\\`[[:lower:]]" s))
        (setq s (concat (upcase (substring s 0 1)) (substring s 1))))
      ;; Mid-sentence: lower case the first word, unless it is I or an acronym.
      (when (and before (string-match-p "[[:alnum:],;]" (string before))
                 (dictate--ordinary-capital-p s))
        (setq s (dictate--lower-first s))))
    ;; Text going into the middle of a sentence does not end it.
    (when (and next (string-match-p "[[:lower:][:digit:]]" (string next))
               (string-suffix-p "." s))
      (setq s (substring s 0 -1)))
    (when (and before (not spaced)
               (or closing
                   (not (memq before '(?\( ?\[ ?\{ ?\" ?' ?“ ?‘ ?/ ?—)))))
      (setq s (concat " " s)))
    (when (and after (not (memq after '(?\s ?\t ?\n ?. ?, ?\; ?: ?! ?? ?\) ?\] ?\} ?\" ?' ?” ?’))))
      (setq s (concat s " ")))
    s))

(defun dictate--context (pos)
  "Return (BEFORE AFTER SPACED NEXT CLOSING) for inserting at POS.
See `dictate--fit'."
  (save-excursion
    (goto-char pos)
    (let* ((after (char-after pos))
           (next (save-excursion
                   (skip-chars-forward " \t")
                   (and (not (eolp)) (char-after))))
           (spaced (and (char-before pos)
                        (memq (char-before pos) '(?\s ?\t ?\n))))
           (before (progn (skip-chars-backward " \t")
                          (and (not (bolp)) (char-before))))
           ;; A straight quote after a word closes a quotation.
           (closing (and (memq before '(?\" ?'))
                         (> (1- (point)) (line-beginning-position))
                         (not (memq (char-before (1- (point)))
                                    '(?\s ?\t ?\( ?\[ ?\{ ?\" ?“))))))
      (list before after (or spaced (and (null before) t)) next closing))))

(defun dictate--insert-text (text session &optional gap)
  "Type the dictated TEXT at SESSION's marker, fitted to its surroundings.
GAP is the seconds of quiet before it; see `dictate--join'."
  (if (dictate--read-only-p session)
      (dictate--copy (if (and (dictate--session-copied session)
                              (string-suffix-p "\n" (current-kill 0 t)))
                         text
                       (concat " " text))
                     session)
    (let ((marker (dictate--session-marker session)))
      (with-current-buffer (marker-buffer marker)
        (let* ((joined (if (dictate--session-heading session)
                           ;; The heading "new heading" started, said alone.
                           (progn (setf (dictate--session-heading session) nil)
                                  (concat (dictate--title text) "\n"))
                         (dictate--join text session gap)))
               (s (if dictate-smart-spacing
                      (apply #'dictate--fit joined (dictate--context marker))
                    joined))
               (region (dictate--put s session)))
          (setf (dictate--session-period session)
                (and (eq (char-before (cdr region)) ?.) (cdr region)))
          (run-hook-with-args 'dictate-after-insert-hook (car region) (cdr region))
          (unless (dictate--session-live session)
            (message "Dictate: %s" (string-trim s))))))))

;;;; Spoken commands

(defun dictate--command-regexp (words)
  "Return a regexp matching the spoken WORDS.
The words may also be run together or joined by a hyphen (newline,
new-line)."
  (concat "\\b" (mapconcat #'regexp-quote (split-string words) "[- ]?") "\\b"))

(defconst dictate--literal-mark (string #xE000)
  "Character put inside a command's words said after \"literal\".
No command matches them then; it is taken out again before typing.")

(defun dictate--protect-literal (text)
  "Return TEXT with each command said after `dictate-literal-word' hidden.
The literal word is dropped, and `dictate--literal-mark' goes after the
first letter of the command's words, so that they are typed as words."
  (if (not dictate-literal-word)
      text
    (let ((case-fold-search t)
          (literal (concat "\\b" (regexp-quote dictate-literal-word) "[ \t,]+"))
          (pos 0))
      (while (string-match literal text pos)
        (let* ((start (match-beginning 0))
               (words (match-end 0))
               (end (seq-reduce
                     (lambda (best c)
                       (if (and (eq (string-match (dictate--command-regexp (car c))
                                                  text words)
                                    words)
                                (> (match-end 0) (or best 0)))
                           (match-end 0)
                         best))
                     dictate-commands nil)))
          (if (not end)
              (setq pos words)
            (setq text (concat (substring text 0 start)
                               (substring text words (1+ words))
                               dictate--literal-mark
                               (substring text (1+ words))))
            (setq pos (+ start (- end words) 1)))))
      text)))

(defun dictate--unprotect-literal (text)
  "Return TEXT without the marks `dictate--protect-literal' put in it."
  (and text (replace-regexp-in-string dictate--literal-mark "" text t t)))

(defun dictate--parse-commands (text)
  "Split TEXT into strings to type and (command . ACTION) items.
A phrase that is nothing but a command is that command.  A phrase
that starts with a command marked `rest' is (rest WORDS ACTION REST),
REST being the words said after it.  Commands marked to work anywhere
are also found inside phrases, and those marked `end' as its last
words.  Commands said after `dictate-literal-word' are typed as words."
  (mapcar (lambda (item)
            (cond ((stringp item) (dictate--unprotect-literal item))
                  ((memq (car item) '(rest text))
                   (list (car item) (nth 1 item) (nth 2 item)
                         (dictate--unprotect-literal (nth 3 item))))
                  (t item)))
          (dictate--parse-protected (dictate--protect-literal text))))

(defun dictate--text-commands (text)
  "Return where commands marked `text' are said in TEXT.
Each is (START END COMMAND), in order, none overlapping."
  (let ((case-fold-search t)
        (found nil))
    (dolist (c dictate-commands)
      (when (eq (nth 2 c) 'text)
        (let ((pos 0))
          (while (string-match (dictate--command-regexp (car c)) text pos)
            (push (list (match-beginning 0) (match-end 0) c) found)
            (setq pos (match-end 0))))))
    (let ((end 0) (result nil))
      (dolist (f (sort found (lambda (a b) (< (car a) (car b)))))
        (when (>= (car f) end)
          (push f result)
          (setq end (nth 1 f))))
      (nreverse result))))

(defun dictate--parse-protected (text)
  "Split TEXT, protected by `dictate--protect-literal', as
`dictate--parse-commands' says.  Each command marked `text' is
\(text WORDS ACTION REST), REST being the first words after it; the
commands among the words after those follow it.  A phrase that starts
with a command marked `rest' is that command."
  (let ((found (dictate--text-commands text))
        (plain nil))
    (if (or (not found)
            (progn (setq plain (dictate--parse-plain text))
                   (and (null (cdr plain)) (eq (car-safe (car plain)) 'rest))))
        (or plain (dictate--parse-plain text))
      (let ((before (string-trim (substring text 0 (car (car found))))))
        (append
         (unless (string-empty-p before) (dictate--parse-plain before))
         (cl-loop for (_start end c) in found
                  for rest on found
                  append
                  (let* ((after (string-trim
                                 (substring text end (and (cadr rest) (car (cadr rest))))
                                 "[ \t,;:]+" "[ \t]+"))
                         (items (unless (string-empty-p after)
                                  (dictate--parse-plain after))))
                    (if (stringp (car items))
                        (cons (list 'text (car c) (nth 1 c) (car items)) (cdr items))
                      (cons (list 'text (car c) (nth 1 c) "") items)))))))))

(defun dictate--parse-plain (text)
  "Split TEXT, which holds no command marked `text', as
`dictate--parse-commands' says."
  (let* ((case-fold-search t)
         (rest-text nil)
         (whole (seq-find
                 (lambda (c)
                   (and (not (memq (nth 2 c) '(rest text)))
                        (string-match-p
                         (concat "\\`[[:space:][:punct:]]*"
                                 (dictate--command-regexp (car c))
                                 "[[:space:][:punct:]]*\\'")
                         text)))
                 dictate-commands))
         (rest (and (not whole)
                    (seq-find
                     (lambda (c)
                       (and (eq (nth 2 c) 'rest)
                            (string-match
                             (concat "\\`[[:space:][:punct:]]*"
                                     (dictate--command-regexp (car c))
                                     "[[:space:][:punct:]]*"
                                     "\\([[:alnum:]]\\(?:.\\|\n\\)*?\\)[[:space:].]*\\'")
                             text)
                            (setq rest-text (match-string 1 text))))
                     dictate-commands))))
    (cond
     (whole (list (cons 'command (nth 1 whole))))
     (rest (list (list 'rest (car rest) (nth 1 rest) rest-text)))
     (t
      (let ((items nil) (pos 0) (done nil))
        (while (not done)
          (let ((best nil) (best-start nil) (best-end nil))
            (dolist (c dictate-commands)
              (when (and (eq (nth 2 c) t)
                         (string-match
                          (concat "[,;]?[ \t]*" (dictate--command-regexp (car c))
                                  "[.,!?;:]*[ \t]*")
                          text pos)
                         (or (null best-start) (< (match-beginning 0) best-start)))
                (setq best c
                      best-start (match-beginning 0)
                      best-end (match-end 0))))
            (if (not best)
                (setq done t)
              (setq items (dictate--split-end
                           (string-trim (substring text pos best-start)) items))
              (push (cons 'command (nth 1 best)) items)
              (setq pos best-end))))
        (setq items (dictate--split-end (string-trim (substring text pos)) items))
        (nreverse items))))))

(defun dictate--split-end (text items)
  "Push TEXT onto ITEMS, splitting off a command it ends with.
Only commands marked `end' in `dictate-commands' are looked for.
Return the new ITEMS, newest first."
  (let* ((case-fold-search t)
         (start nil)
         (end (seq-find
               (lambda (c)
                 (and (eq (nth 2 c) 'end)
                      (string-match
                       (concat "[ \t,;]+" (dictate--command-regexp (car c))
                               "[.,!?;:]*\\'")
                       text)
                      (setq start (match-beginning 0))))
               dictate-commands)))
    (when end
      (setq text (string-trim (substring text 0 start))))
    (unless (string-empty-p text) (push text items))
    (when end (push (cons 'command (nth 1 end)) items))
    items))

(defun dictate--punctuation-p (string)
  "Return non-nil when STRING is a single punctuation mark."
  (string-match-p "\\`[.,;:!?]\\'" string))

(defun dictate--run-command (action session)
  "Carry out the spoken command ACTION for SESSION.
A string is typed as it is.  A punctuation mark goes right after the
last word, replacing a mark dictation typed there.  A function is
called with point where dictation types.  A heading begun with
\"new heading\" alone no longer waits for its text."
  (setf (dictate--session-heading session) nil)
  (cond
   ((stringp action)
    (if (dictate--read-only-p session)
        (progn
          (when (and (dictate--punctuation-p action)
                     (dictate--session-copied session))
            (let ((last (current-kill 0 t)))
              (when (string-match "[.,;:!?]?[ \t]*\\'" last)
                (kill-new (substring last 0 (match-beginning 0)) t))))
          (dictate--copy action session))
      (let ((marker (dictate--session-marker session)))
        (with-current-buffer (marker-buffer marker)
          (unless (string-prefix-p "\n" action)
            (save-excursion
              (goto-char marker)
              (let ((end (point)))
                (skip-chars-backward " \t")
                (when (and (dictate--punctuation-p action)
                           (memq (char-before) '(?. ?, ?\; ?: ?! ??))
                           (dictate--typed-p session (1- (point))))
                  (backward-char))
                (delete-region (point) end))))
          ;; An opening mark keeps the space before it, but not at the
          ;; start of a line or after another opening mark.
          (dictate--put (if (and (string-prefix-p " " action)
                                 (save-excursion
                                   (goto-char marker)
                                   (or (bolp)
                                       (memq (char-before)
                                             '(?\s ?\t ?\( ?\[ ?\{ ?\" ?“)))))
                            (substring action 1)
                          action)
                        session)
          (setf (dictate--session-period session) nil)))))
   ((functionp action)
    (let* ((dictate--command-session session)
           (dictate--marker-moved nil)
           (marker (dictate--session-marker session))
           (buffer (marker-buffer marker)))
      (if (dictate--read-only-p session)
          (funcall action)
        (with-current-buffer buffer
          (let ((at-point (= (point) marker)))
            (save-excursion
              (goto-char marker)
              (funcall action)
              ;; The next text goes where the command left point, unless
              ;; it moved the marker itself (`dictate-mark-here').
              (when (and (eq (marker-buffer marker) buffer)
                         (not dictate--marker-moved))
                (set-marker marker (point))))
            (when (and at-point (eq (marker-buffer marker) buffer))
              (goto-char marker)))))))))

(defun dictate--run-rest-command (session words action text)
  "Call ACTION, the spoken command WORDS, with TEXT, the words after them.
It runs in the selected window's buffer; SESSION's text stays where it
was.  An error is shown, not raised, so dictation goes on."
  (let ((dictate--command-session session))
    (condition-case err
        (progn
          (with-current-buffer (window-buffer (selected-window))
            (funcall action text))
          (message "Dictate: %s: %s" (downcase words) text)
          (dictate--feedback 'done))
      (error (message "Dictate: \"%s\" failed: %s"
                      (downcase words) (error-message-string err))
             (dictate--feedback 'failed)))))

(defun dictate--run-text-command (session words action text)
  "Call ACTION, the spoken command WORDS, with TEXT where SESSION types.
What it types is one step for `dictate-delete-last'.  When it does
nothing, or the buffer cannot be changed, WORDS and TEXT are typed."
  (let* ((marker (dictate--session-marker session))
         (buffer (marker-buffer marker))
         (said (string-trim (concat words " " text)))
         (done
          (and (not (dictate--read-only-p session))
               (with-current-buffer buffer
                 (let ((at-point (= (point) marker))
                       (dictate--command-session session)
                       (start (marker-position marker))
                       (result nil))
                   (save-excursion
                     (goto-char marker)
                     (setq result (funcall action text))
                     (when result
                       (push (cons (copy-marker start) (copy-marker (point)))
                             (dictate--session-history session))
                       (set-marker marker (point))
                       (setf (dictate--session-period session) nil)))
                   (when (and result at-point) (goto-char marker))
                   result)))))
    (unless done
      (dictate--insert-text said session))))

(defun dictate--outline-char ()
  "Return the character that starts headings in this buffer, or nil.
That is ?* in Org and ?# in Markdown."
  (cond ((derived-mode-p 'org-mode) ?*)
        ((derived-mode-p 'markdown-mode) ?#)))

(defun dictate--heading-level (char)
  "Return the level of the heading made of CHAR above point, or 0."
  (save-excursion
    (if (re-search-backward (format "^\\(%s+\\) " (regexp-quote (string char))) nil t)
        (length (match-string 1))
      0)))

(defun dictate--fresh-line ()
  "Start a new line at point, unless the line before point is empty."
  (if (looking-back "^[ \t]*" (line-beginning-position))
      (delete-region (line-beginning-position) (point))
    (insert "\n")))

(defun dictate--title (text)
  "Return TEXT as a heading or item: trimmed, with a capital, and
without a full stop, comma or semicolon at the end."
  (let ((s (string-trim (string-trim text) nil "[.,;]+")))
    (if (string-empty-p s) s
      (concat (upcase (substring s 0 1)) (substring s 1)))))

(defun dictate--new-heading (text deeper)
  "Start a heading with TEXT, one level DEEPER than the one above if non-nil.
Return nil outside Org and Markdown."
  (when-let* ((char (dictate--outline-char)))
    (let* ((above (dictate--heading-level char))
           (level (if deeper (1+ above) (max 1 above)))
           (title (dictate--title text)))
      (dictate--fresh-line)
      (insert (make-string level char) " ")
      (if (string-empty-p title)
          (when dictate--command-session
            (setf (dictate--session-heading dictate--command-session) t))
        (insert title "\n"))
      t)))

(defun dictate-new-heading (text)
  "Start a heading with TEXT, at the level of the heading above.
In Org and Markdown; say \"new heading\".  With TEXT \"\", what you say
next is the heading.  Return nil elsewhere."
  (dictate--new-heading text nil))

(defun dictate-new-subheading (text)
  "Start a heading with TEXT, one level below the heading above.
In Org and Markdown; say \"new subheading\".  Return nil elsewhere."
  (dictate--new-heading text t))

(defun dictate--new-item (text checkbox)
  "Start a list item with TEXT, with a CHECKBOX if non-nil.
Return nil outside Org and Markdown."
  (when (dictate--outline-char)
    (let ((indent (save-excursion
                    (beginning-of-line)
                    (and (looking-at "\\([ \t]*\\)\\(?:[-+]\\|[0-9]+[.)]\\) ")
                         (match-string 1)))))
      (dictate--fresh-line)
      (insert (or indent "") (if checkbox "- [ ] " "- ") (dictate--title text))
      t)))

(defun dictate-new-item (text)
  "Start a list item with TEXT, below the one at point if there is one.
In Org and Markdown; say \"new item\".  Return nil elsewhere."
  (dictate--new-item text nil))

(defun dictate-new-checkbox (text)
  "Start a list item with a checkbox and TEXT.
In Org and Markdown; say \"new checkbox\".  Return nil elsewhere."
  (dictate--new-item text t))

(defun dictate--feedback (result)
  "Let you hear RESULT, `done' or `failed', of a spoken command.
See `dictate-command-feedback'."
  (let ((feedback dictate-command-feedback))
    (cond
     ((null feedback))
     ((and (functionp feedback) (not (eq feedback 'tone)))
      (funcall feedback result))
     (t
      (let ((player (executable-find dictate-play-program))
            (sound (cond ((stringp feedback)
                          (and (eq result 'done) (list (expand-file-name feedback))))
                         ((string-match-p "ffplay" dictate-play-program)
                          (list "-f" "lavfi"
                                (if (eq result 'done)
                                    "sine=frequency=880:duration=0.1"
                                  "sine=frequency=220:duration=0.25"))))))
        (unless (and player sound
                     (ignore-errors
                       (make-process :name "dictate-feedback"
                                     :command (append (list player) dictate-play-args sound)
                                     :noquery t)))
          (ding t)))))))

(defun dictate-mark-here ()
  "Type what you dictate from now on at the cursor, not where it went so far.
Move to another place, or buffer, and run this, or say \"voice mark\"
or \"type here\": the next phrase goes at point in the selected window.
You can go on typing elsewhere meanwhile."
  (interactive)
  (let ((session (or dictate--command-session dictate--recording))
        (window (selected-window)))
    (cond
     ((not session) (user-error "Dictate: not dictating"))
     ((dictate--session-meeting session)
      (user-error "Dictate: a meeting's transcript stays where it started"))
     (t
      (set-marker (dictate--session-marker session)
                  (window-point window) (window-buffer window))
      (setf (dictate--session-period session) nil
            (dictate--session-copied session) nil
            (dictate--session-heading session) nil)
      (when dictate--command-session
        (setq dictate--marker-moved t)
        (dictate--feedback 'done))
      (dictate--update-mode-line)
      (message "Dictate: typing here, in %s" (buffer-name (window-buffer window)))))))

(defun dictate--typed-p (session pos)
  "Return non-nil when the character at POS was typed by SESSION."
  (seq-some (lambda (r) (and (<= (car r) pos) (< pos (cdr r))))
            (dictate--session-history session)))

(defun dictate-delete-last ()
  "Delete the last phrase or command typed by dictation.
Say \"delete that\" while dictating, or run it as a command; each call
goes one phrase further back."
  (interactive)
  (let* ((session (or dictate--command-session dictate--last-session))
         (last (and session
                    (progn (unless dictate--command-session
                             (dictate--desktop-check session))
                           (pop (dictate--session-history session))))))
    (if (not (and last (marker-buffer (car last))))
        (message "Dictate: nothing to delete")
      (with-current-buffer (marker-buffer (car last))
        (if buffer-read-only
            (message "Dictate: the buffer is read-only")
          (delete-region (car last) (cdr last))
          (setf (dictate--session-period session) nil
                (dictate--session-heading session) nil)
          (unless dictate--command-session
            (dictate--desktop-sync session))
          (message "Dictate: deleted")))
      (set-marker (car last) nil)
      (set-marker (cdr last) nil))))

(defun dictate-stop-dictating ()
  "Stop dictating, as the spoken command \"stop dictating\" does."
  (interactive)
  (when (and dictate--recording
             (not (dictate--session-stopping dictate--recording)))
    (dictate--stop)))

;;;; Recent phrases: replay, transcribe again, correct

(defun dictate--audio-directory ()
  "Return the private folder for recent phrases' audio, making it if needed."
  (unless (and dictate--audio-directory (file-directory-p dictate--audio-directory))
    ;; make-temp-file makes the folder readable by its owner only.
    (setq dictate--audio-directory (make-temp-file "dictate-audio-" t)))
  dictate--audio-directory)

(defun dictate--delete-audio ()
  "Delete the audio of all recent phrases."
  (when (and dictate--audio-directory (file-directory-p dictate--audio-directory))
    (delete-directory dictate--audio-directory t))
  (setq dictate--audio-directory nil)
  (dolist (phrase dictate--phrases)
    (plist-put phrase :wav nil)))

(add-hook 'kill-emacs-hook #'dictate--delete-audio)

(defun dictate--forget (phrase)
  "Delete PHRASE's audio and markers."
  (when-let* ((wav (plist-get phrase :wav))) (ignore-errors (delete-file wav)))
  (dolist (key '(:start :end))
    (when-let* ((m (plist-get phrase key))) (set-marker m nil))))

(defun dictate--remember (wav language start end)
  "Remember a phrase: its audio WAV, its LANGUAGE, and its text from START to END.
Keep `dictate-recent-phrases' phrases; delete the audio of older ones.
START and END are markers, or nil when no text was typed."
  (if (not (and wav (> dictate-recent-phrases 0)))
      (when wav (ignore-errors (delete-file wav)))
    (let ((kept (expand-file-name (file-name-nondirectory wav)
                                  (dictate--audio-directory))))
      (rename-file wav kept t)
      (push (list :wav kept :language language :start start :end end)
            dictate--phrases)
      (when (> (length dictate--phrases) dictate-recent-phrases)
        (mapc #'dictate--forget (nthcdr dictate-recent-phrases dictate--phrases))
        (setq dictate--phrases (seq-take dictate--phrases dictate-recent-phrases))))))

(defun dictate--phrase-at (pos)
  "Return the recent phrase whose text in the current buffer holds POS."
  (seq-find (lambda (phrase)
              (let ((start (plist-get phrase :start))
                    (end (plist-get phrase :end)))
                (and start end
                     (eq (marker-buffer start) (current-buffer))
                     (< start end)
                     (<= start pos) (<= pos end))))
            dictate--phrases))

(defun dictate--phrase ()
  "Return the dictated phrase at point, or else the last one."
  (or (dictate--phrase-at (point))
      (car dictate--phrases)
      (user-error (if (> dictate-recent-phrases 0)
                      "Dictate: nothing dictated yet"
                    "Dictate: no phrases are kept; see `dictate-recent-phrases'"))))

(defun dictate--phrase-audio (phrase)
  "Return PHRASE's audio file, or signal an error when it is gone."
  (let ((wav (plist-get phrase :wav)))
    (unless (and wav (file-exists-p wav))
      (user-error "Dictate: the audio of that phrase is no longer kept"))
    wav))

(defun dictate--show-phrase (phrase)
  "Briefly highlight PHRASE's text, when it is in the current buffer."
  (let ((start (plist-get phrase :start))
        (end (plist-get phrase :end)))
    (when (and start (eq (marker-buffer start) (current-buffer)) (< start end))
      (require 'pulse)
      (pulse-momentary-highlight-region start end))))

(defvar dictate--player nil
  "The process playing a phrase, or nil.")

;;;###autoload
(defun dictate-replay ()
  "Play the audio of the dictated phrase at point, or of the last phrase.
Run it again while it plays to stop."
  (interactive)
  (if (process-live-p dictate--player)
      (progn (delete-process dictate--player)
             (setq dictate--player nil))
    (let* ((phrase (dictate--phrase))
           (wav (dictate--phrase-audio phrase))
           (player (or (executable-find dictate-play-program)
                       (user-error "Dictate: %s not found; set `dictate-play-program'"
                                   dictate-play-program))))
      (dictate--show-phrase phrase)
      (setq dictate--player
            (make-process :name "dictate-play"
                          :command (append (list player) dictate-play-args (list wav))
                          :connection-type 'pipe
                          :noquery t)))))

(defun dictate--read-language (prompt)
  "Ask for a language code with PROMPT; an empty answer means detect it."
  (let ((code (completing-read prompt (cons "auto" dictate-languages))))
    (unless (member code '("" "auto")) code)))

;;;###autoload
(defun dictate-retranscribe (&optional ask)
  "Transcribe the dictated phrase at point, or the last one, again.
Its text is replaced.  Use it after adding to `dictate-vocabulary' or
`dictate-corrections'.  With a prefix argument ASK, ask which language
the phrase was in; otherwise the language it was dictated in is used."
  (interactive "P")
  (let* ((phrase (dictate--phrase))
         (wav (dictate--phrase-audio phrase))
         (start (plist-get phrase :start))
         (language (if ask
                       (dictate--read-language "Language of the phrase: ")
                     (plist-get phrase :language))))
    (unless (and start (marker-buffer start))
      (user-error "Dictate: that phrase typed nothing that can be replaced"))
    (when (buffer-local-value 'buffer-read-only (marker-buffer start))
      (user-error "Dictate: the buffer is read-only"))
    (dictate--show-phrase phrase)
    (let ((dictate-language language))
      (dictate--transcribe
       wav
       (lambda (text)
         (when-let* ((text (dictate--process-text text)))
           (plist-put phrase :language language)
           (dictate--replace-phrase phrase text)))))))

(defun dictate--replace-phrase (phrase text)
  "Replace the text PHRASE typed with TEXT, fitted to its surroundings."
  (let ((start (plist-get phrase :start))
        (end (plist-get phrase :end)))
    (when (marker-buffer start)
      (with-current-buffer (marker-buffer start)
        (let ((session (dictate--session-create :marker (copy-marker start) :live t)))
          (save-excursion (delete-region start end))
          (dictate--insert text session)
          (set-marker end (dictate--session-marker session))
          (set-marker (dictate--session-marker session) nil)
          (message "Dictate: %s" (buffer-substring-no-properties start end)))))))

(defun dictate--correction-bounds ()
  "Return (START . END) of the region, or of the word at point, or nil."
  (if (use-region-p)
      (cons (region-beginning) (region-end))
    (bounds-of-thing-at-point 'word)))

(declare-function ispell-set-spellchecker-params "ispell" ())
(declare-function ispell-accept-buffer-local-defs "ispell" ())
(declare-function ispell--run-on-word "ispell" (word))
(declare-function ispell-send-string "ispell" (string))
(declare-function ispell-pdict-save "ispell" (&optional no-query force-save))
(defvar ispell-pdict-modified-p)
(defvar ispell-filter)

(defun dictate--words (text)
  "Return the words in TEXT a spell checker could know, of two letters or more."
  (seq-filter (lambda (word) (string-match-p "\\`[[:alpha:]].*[[:alpha:]]\\'" word))
              (split-string text "[^[:alpha:]'-]+" t "['-]+")))

(defun dictate--add-to-ispell (words)
  "Add those of WORDS ispell does not know to its personal dictionary.
Return the words added."
  (require 'ispell)
  (with-temp-buffer
    (ispell-set-spellchecker-params)
    (ispell-accept-buffer-local-defs)
    ;; It answers t for a known word, its root (a string) for a known
    ;; form, and a list of guesses for one it does not know.
    (let ((added (seq-filter (lambda (word)
                               (setq ispell-filter nil) ; else it keeps the last answer
                               (consp (ispell--run-on-word word)))
                             (delete-dups (copy-sequence words)))))
      (when added
        (dolist (word added)
          (ispell-send-string (concat "*" word "\n")))
        (setq ispell-pdict-modified-p t)
        (ispell-pdict-save t))
      added)))

(defun dictate--add-to-word-list (words file)
  "Add those of WORDS not yet in FILE, a word list, one per line.
Return the words added."
  (let* ((file (expand-file-name file))
         (known (and (file-exists-p file)
                     (with-temp-buffer
                       (insert-file-contents file)
                       (split-string (buffer-string) "\n" t))))
         (added (seq-difference (delete-dups (copy-sequence words)) known)))
    (when added
      (make-directory (file-name-directory file) t)
      (with-temp-buffer
        (when (file-exists-p file)
          (insert-file-contents file)
          (goto-char (point-max))
          (unless (bolp) (insert "\n")))
        (insert (mapconcat #'identity added "\n") "\n")
        (write-region nil nil file nil 'silent)))
    added))

(defun dictate--add-to-dictionary (meant)
  "Add the words of MEANT to `dictate-dictionary'; return those added.
A spell checker that fails is reported, not raised."
  (let ((words (dictate--words meant)))
    (when (and words dictate-dictionary)
      (condition-case err
          (if (eq dictate-dictionary 'ispell)
              (dictate--add-to-ispell words)
            (dictate--add-to-word-list words dictate-dictionary))
        (error (message "Dictate: could not add %s to the dictionary: %s"
                        (string-join words ", ") (error-message-string err))
               (sit-for 1)
               nil)))))

;;;###autoload
(defun dictate-correct (heard meant)
  "Replace HEARD with MEANT here, and in everything dictated from now on.
HEARD defaults to the region, or the word at point, which is replaced
right away.  The correction is kept in `dictate-corrections-file'.
MEANT may be empty, to drop a word such as \"um\"."
  (interactive
   (let* ((bounds (dictate--correction-bounds))
          (here (and bounds (buffer-substring-no-properties (car bounds) (cdr bounds))))
          (heard (string-trim
                  (read-string (if here (format "Correct (default %s): " here) "Correct: ")
                               nil nil here))))
     (when (string-empty-p heard) (user-error "Dictate: nothing to correct"))
     (list heard (string-trim (read-string (format "Replace \"%s\" with: " heard))))))
  (let ((bounds (dictate--correction-bounds))
        (case-fold-search t))
    (when (and bounds (not buffer-read-only)
               (string-match-p (concat "\\`" (dictate--correction-regexp heard) "\\'")
                               (buffer-substring-no-properties (car bounds) (cdr bounds))))
      (let ((found (buffer-substring-no-properties (car bounds) (cdr bounds))))
        (save-excursion
          (goto-char (car bounds))
          (delete-region (car bounds) (cdr bounds))
          (insert (dictate--match-case found meant))
          (when (string-empty-p meant)
            (delete-horizontal-space)
            (unless (or (bolp) (eolp) (memq (char-after) '(?. ?, ?\; ?: ?! ??)))
              (insert " ")))))))
  (let ((corrections (seq-remove (lambda (c) (eq t (compare-strings (car c) nil nil
                                                                     heard nil nil t)))
                                 (dictate--learned-corrections))))
    (dictate--write-corrections (append corrections (list (cons heard meant)))))
  (let ((added (dictate--add-to-dictionary meant)))
    (message "Dictate: \"%s\" will be written \"%s\" from now on%s%s" heard meant
             (if added
                 (format "; added %s to the dictionary" (string-join added ", "))
               "")
             (if (dictate--clean-up-p) "" "; corrections are off"))))

;;;###autoload
(defun dictate-toggle-corrections ()
  "Turn corrections, filler words and vocabulary off, or back on.
Off, you get exactly what the model heard; see
`dictate-use-corrections'.  It lasts until Emacs exits."
  (interactive)
  (setq dictate-use-corrections (not dictate-use-corrections))
  (message "Dictate: corrections %s" (if dictate-use-corrections "on" "off")))

;;;###autoload
(defun dictate-switch-language (&optional language)
  "Dictate in LANGUAGE, or else in the next one of `dictate-languages'.
LANGUAGE \"auto\" lets the model detect it.  Interactively, with a
prefix argument or when `dictate-languages' has only one, ask.
It applies from the next phrase on, also while dictating, so it can be
a spoken command: (\"switch language\" dictate-switch-language)."
  (interactive
   (list (when (or current-prefix-arg (null (cdr dictate-languages)))
           (or (dictate--read-language "Dictate in: ") "auto"))))
  (setq dictate-language
        (cond ((null language)
               (or (cadr (member dictate-language dictate-languages))
                   (car dictate-languages)))
              ((equal language "auto") nil)
              (t language)))
  (setq language dictate-language)
  (dictate--update-mode-line)
  (message "Dictate: now in %s" (or language "any language (detected)")))

;;;; Transcribing files

(declare-function dired-get-filename "dired")

(defconst dictate--file-extensions '(("text" . "txt") ("srt" . "srt") ("vtt" . "vtt"))
  "The file name extension of each transcript format.")

(defun dictate--transcript-file (file format)
  "Return the transcript of FILE in FORMAT: beside FILE, with its extension."
  (concat (file-name-sans-extension file) "."
          (cdr (assoc format dictate--file-extensions))))

(defun dictate--correct-transcript (file)
  "Make the corrections in the transcript FILE, and leave out fillers.
Subtitle numbers and times are left alone.  Nothing is changed when
`dictate-use-corrections' is off."
  (when (and (dictate--clean-up-p)
             (or dictate-filler-words
                 dictate-corrections (dictate--learned-corrections)))
    (with-temp-buffer
      (let ((coding-system-for-read 'utf-8)
            (coding-system-for-write 'utf-8))
        (insert-file-contents file)
        (goto-char (point-min))
        (while (not (eobp))
          (let* ((line (buffer-substring (line-beginning-position) (line-end-position)))
                 (fixed (if (string-match-p "\\`\\(?:[0-9]*\\|WEBVTT.*\\|.*-->.*\\)\\'" line)
                            line
                          (dictate--apply-corrections
                           (dictate--remove-fillers line)))))
            (unless (equal fixed line)
              (delete-region (line-beginning-position) (line-end-position))
              (insert fixed)))
          (forward-line 1))
        (write-region nil nil file nil 'silent)))))

(defun dictate--run (name command callback)
  "Run COMMAND in the background as process NAME.
Call CALLBACK with nil when it succeeds, or else with the last
lines it printed."
  (let ((out (generate-new-buffer (format " *%s*" name))))
    (make-process
     :name name
     :buffer out
     :command command
     :connection-type 'pipe
     :coding 'utf-8
     :noquery t
     :sentinel
     (lambda (process _event)
       (unless (process-live-p process)
         (let ((failure (unless (zerop (process-exit-status process))
                          (dictate--tail out))))
           (kill-buffer out)
           (funcall callback failure)))))))

;;;###autoload
(defun dictate-transcribe-file (file &optional format output language)
  "Transcribe the speech in FILE, a video or audio file.
The transcript is written in FORMAT, by default `dictate-file-format',
to OUTPUT, by default beside FILE with the format's extension, and
shown when it is done.  It runs in the background; the corrections of
`dictate-correct' are made in it.  LANGUAGE is the language spoken, a
code such as \"hu\", or \"auto\" to let the model tell; by default
`dictate-language'.  Interactively, in Dired the file at point
is offered; when `dictate-languages' has more than one, you are asked
which language it is in; and with a prefix argument you are asked for
the format and where to write the transcript."
  (interactive
   (let* ((here (and (derived-mode-p 'dired-mode) (dired-get-filename nil t)))
          (file (expand-file-name
                 (read-file-name "Transcribe file: " nil here t
                                 (and here (file-name-nondirectory here)))))
          (format (if current-prefix-arg
                      (completing-read "Format: " dictate--file-extensions nil t
                                       nil nil dictate-file-format)
                    dictate-file-format))
          (language (when (cdr dictate-languages)
                      (let ((current (or dictate-language "auto")))
                        (completing-read (format "Language (default %s): " current)
                                         (cons "auto" dictate-languages)
                                         nil nil nil nil current))))
          (output (dictate--transcript-file file format)))
     (when current-prefix-arg
       (setq output (read-file-name "Write the transcript to: "
                                    (file-name-directory output) nil nil
                                    (file-name-nondirectory output))))
     (when (and (file-exists-p output)
                (not (y-or-n-p (format "%s exists; replace it? "
                                       (abbreviate-file-name output)))))
       (user-error "Dictate: nothing transcribed"))
     (list file format output language)))
  (setq file (expand-file-name file)
        format (or format dictate-file-format))
  (unless (assoc format dictate--file-extensions)
    (user-error "Dictate: unknown format %s; use text, srt or vtt" format))
  (unless (file-readable-p file)
    (user-error "Dictate: cannot read %s" file))
  (setq output (expand-file-name (or output (dictate--transcript-file file format))))
  (let* ((ffmpeg (dictate--ffmpeg))
         (program (dictate--program))
         (clean (dictate--clean-up-p))
         (name (file-name-nondirectory file))
         (wav (progn (dictate--model) (dictate--wav-name)))
         ;; A whole recording is punctuated by the model: nobody said "period".
         (arguments (let ((dictate-punctuation 'model)
                          (dictate-language (cond ((member language '("auto" auto)) nil)
                                                  (language)
                                                  (t dictate-language))))
                      (append (dictate--arguments wav)
                              (when dictate-file-speakers (dictate--diarize-arguments))
                              (list "--format" format "--output" output))))
         (done
          (lambda (failure)
            (ignore-errors (delete-file wav))
            (setq dictate--jobs (max 0 (1- dictate--jobs)))
            (dictate--update-mode-line)
            (if failure
                (message "Dictate: could not transcribe %s: %s" name failure)
              (let ((dictate-use-corrections clean))
                (dictate--correct-transcript output))
              (let ((buffer (find-buffer-visiting output)))
                (if buffer
                    (with-current-buffer buffer (revert-buffer t t t))
                  (setq buffer (find-file-noselect output)))
                (display-buffer buffer))
              (message "Dictate: transcribed %s to %s"
                       name (abbreviate-file-name output))))))
    (cl-incf dictate--jobs)
    (dictate--update-mode-line)
    (message "Dictate: transcribing %s…" name)
    (dictate--to-wav ffmpeg file wav
                     (lambda (failure)
                       (if failure
                           (funcall done failure)
                         (dictate--run "dictate-transcribe-file"
                                       (cons program arguments) done))))))

(defun dictate--wav-name ()
  "Return a new file name for a WAV in the private audio folder."
  ;; make-temp-file makes it readable by its owner only.
  (make-temp-file (expand-file-name "file-" (dictate--audio-directory)) nil ".wav"))

(defun dictate--to-wav (ffmpeg file wav callback)
  "Convert FILE, audio or video, to WAV in the background with FFMPEG.
nemo-speech reads only WAV: 16 kHz mono, like the microphone.  CALLBACK
gets nil when it worked, or else what went wrong."
  (dictate--run "dictate-convert"
                (list ffmpeg "-hide_banner" "-loglevel" "error" "-nostdin" "-y"
                      "-i" file "-vn" "-ac" "1" "-ar" "16000" wav)
                (lambda (failure)
                  (funcall callback (and failure (concat "ffmpeg: " failure))))))

;;;; Timed words

;; For other packages: the words of a recording, each with its time and
;; its speaker.  Corrections and fillers are text rules; here they are
;; made on the words, and a word they change keeps its place in time.

(defun dictate--spread (texts start end)
  "Share START..END among TEXTS in proportion to their length.
Return a list of (START . END), one for each of TEXTS; the last ends
exactly at END."
  (let* ((sizes (mapcar (lambda (text) (max 1 (length text))) texts))
         (total (apply #'+ sizes))
         (time start)
         (result nil))
    (dolist (size sizes)
      (let ((next (+ time (* (- end start) (/ (float size) total)))))
        (push (cons time next) result)
        (setq time next)))
    (when result (setcdr (car result) end))
    (nreverse result)))

(defun dictate--timed-word (word start end speaker)
  "A timed WORD from START to END, said by SPEAKER (or nil)."
  (append (list :word word :start start :end end)
          (and speaker (list :speaker speaker))))

(defun dictate--capitalize-first (word)
  "WORD with its first letter a capital."
  (if (string-empty-p word) word
    (concat (upcase (substring word 0 1)) (substring word 1))))

(defun dictate--filler-word-p (text before)
  "Return non-nil when TEXT, a word after the word BEFORE, is a filler to drop.
As in dictation: in lower case, or with a capital at the start of a
sentence; not joined by a hyphen, nor after a number, as \"mm\" is."
  (let* ((core (replace-regexp-in-string "[,.!?]+\\'" "" text))
         (prev (and before (plist-get before :word)))
         (case-fold-search nil))
    (and (not (string-match-p "-" core))
         (not (and prev (string-match-p "[0-9]\\'" prev)))
         (or (member core (mapcar #'downcase dictate-filler-words))
             (and (or (null prev) (string-match-p "[.?!]\\'" prev))
                  (member core (mapcar #'capitalize dictate-filler-words)))))))

(defun dictate--remove-filler-words (words)
  "WORDS without `dictate-filler-words', and the commas around them.
A full stop on a filler goes to the word before it; the word after a
filler that had a capital gets one."
  (let (result capital)
    (dolist (w words)
      (let ((text (plist-get w :word)))
        (if (dictate--filler-word-p text (car result))
            (progn
              (setq capital (or capital
                                (let ((case-fold-search nil))
                                  (string-match-p "\\`[[:upper:]]" text))))
              (when result
                (let ((before (replace-regexp-in-string
                               ",\\'" "" (plist-get (car result) :word))))
                  (when (string-match "[.?!…]+\\'" text)
                    (setq before (concat before (match-string 0 text))))
                  (setcar result (plist-put (car result) :word before)))))
          (when capital
            (setq w (plist-put w :word (dictate--capitalize-first text))
                  capital nil))
          (push w result))))
    (nreverse result)))

(defun dictate--correct-words (words heard meant)
  "WORDS with every HEARD corrected to MEANT; see `dictate--clean-words'.
One search over the words' text, and one pass to rebuild them, so a
long recording with many corrections stays quick."
  (let* ((vec (vconcat words))
         (texts (vconcat (mapcar (lambda (w) (plist-get w :word)) words)))
         (text (mapconcat #'identity texts " "))
         (starts (let ((at 0) list)
                   (mapc (lambda (x) (push at list) (setq at (+ at 1 (length x)))) texts)
                   (vconcat (nreverse list))))
         (regexp (dictate--correction-regexp heard))
         (case-fold-search t)
         (pos 0) (k 0) (last -1) runs)
    ;; Each match: (I J . NEW), the run of words I..J and its new text.
    (while (string-match regexp text pos)
      (let ((beg (match-beginning 0))
            (end (match-end 0))
            (found (match-string 0 text)))
        (while (and (< (1+ k) (length starts)) (<= (aref starts (1+ k)) beg))
          (setq k (1+ k)))
        (let ((j k))
          (while (and (< (1+ j) (length starts)) (< (aref starts (1+ j)) end))
            (setq j (1+ j)))
          ;; A match within a word already corrected is left alone.
          (when (> k last)
            (push (cons k (cons j (concat (substring (aref texts k) 0 (- beg (aref starts k)))
                                          (dictate--match-case found meant)
                                          (substring (aref texts j) (- end (aref starts j))))))
                  runs)
            (setq last j)))
        (setq pos (max end (1+ beg)))))
    (if (null runs)
        words
      (let ((i 0) result)
        (dolist (run (nreverse runs))
          (let* ((first (car run)) (j (cadr run)) (new (cddr run))
                 (parts (split-string new))
                 (start (plist-get (aref vec first) :start))
                 (stop (plist-get (aref vec j) :end))
                 (speaker (plist-get (aref vec first) :speaker)))
            (while (< i first) (push (aref vec i) result) (setq i (1+ i)))
            (cond
             ((null parts))
             ((string-match-p "\\`[[:punct:]]+\\'" new)
              (when result
                (setcar result (plist-put (copy-sequence (car result)) :word
                                          (concat (plist-get (car result) :word) new)))))
             (t
              (cl-mapc (lambda (part time)
                         (push (dictate--timed-word part (car time) (cdr time) speaker)
                               result))
                       parts (dictate--spread parts start stop))))
            (setq i (1+ j))))
        (while (< i (length vec)) (push (aref vec i) result) (setq i (1+ i)))
        (nreverse result)))))

(defun dictate--clean-words (words &optional corrections)
  "WORDS, timed-word plists, without fillers and corrected.
CORRECTIONS are (HEARD . MEANT) pairs, by default `dictate-corrections'
and the learnt ones; `none' makes none.  A correction that matches a
run of words replaces it with the words it writes, sharing the run's
time; one that writes nothing drops the run; one that writes only
punctuation joins it to the word before.  WORDS is left as it was."
  (let ((words (dictate--remove-filler-words (mapcar #'copy-sequence words))))
    (dolist (c (cond ((eq corrections 'none) nil)
                     (corrections)
                     (t (append dictate-corrections (dictate--learned-corrections)))))
      ;; A correction of nothing would match everywhere.
      (when (split-string (car c))
        (setq words (dictate--correct-words words (car c) (cdr c)))))
    words))

;;;###autoload
(defun dictate-transcribe-words (file callback &rest options)
  "Transcribe FILE in the background, and give CALLBACK its timed words.
FILE is any audio or video ffmpeg reads.  OPTIONS is a plist:

  :language     a code such as \"hu\", or `auto' to let the model
                tell; by default `dictate-language'.
  :speakers     non-nil to say who speaks each word.
  :corrections  t or nil: make corrections, leave out fillers and
                favour your vocabulary, or give exactly what the model
                heard; by default `dictate-use-corrections'.

CALLBACK is called once with a plist.  When it worked:
\(:words WORDS :duration SECONDS), each word a plist (:word STRING
:start SECONDS :end SECONDS), with :speaker, a number from 1, when you
asked for speakers.  When speakers could not be told apart the words
come without them, and the plist has :speakers-error, a message.  When
it failed: (:error MESSAGE).  Settings are read when you call it, so
changing them meanwhile doesn't change this call.  The audio is kept
only while it runs, in a folder only you can read."
  (setq file (expand-file-name file))
  (unless (file-readable-p file)
    (user-error "Dictate: cannot read %s" file))
  (let* ((ffmpeg (dictate--ffmpeg))
         (program (dictate--program))
         (language (let ((l (plist-get options :language)))
                     (cond ((memq l '(auto nil)) (if (eq l 'auto) nil dictate-language))
                           ((equal l "auto") nil)
                           (t l))))
         (clean (if (plist-member options :corrections)
                    (plist-get options :corrections)
                  (dictate--clean-up-p)))
         (speakers (plist-get options :speakers))
         (speaker-arguments (and speakers (dictate--diarize-arguments)))
         (corrections (and clean (append dictate-corrections
                                         (dictate--learned-corrections))))
         (fillers dictate-filler-words)
         (wav (progn (dictate--model) (dictate--wav-name)))
         (out (make-temp-file (expand-file-name "words-" (dictate--audio-directory))
                              nil ".json"))
         (arguments (let ((dictate-language language)
                          (dictate-use-corrections clean)
                          (dictate-punctuation 'model))
                      (append (dictate--arguments wav)
                              (list "--word-times" "-f" "json" "--force" "-o" out))))
         (finish
          (lambda (result)
            (ignore-errors (delete-file wav))
            (ignore-errors (delete-file out))
            (setq dictate--jobs (max 0 (1- dictate--jobs)))
            (dictate--update-mode-line)
            (funcall callback result)))
         (read
          (lambda (extra)
            (condition-case err
                (let* ((json-object-type 'alist)
                       (json-array-type 'list)
                       (json-key-type 'symbol)
                       (data (json-read-file out))
                       (words (mapcar
                               (lambda (w)
                                 (dictate--timed-word
                                  (alist-get 'word w) (alist-get 'start w) (alist-get 'end w)
                                  ;; Not from the run without speakers.
                                  (and speakers (not extra) (alist-get 'speaker w))))
                               (alist-get 'words data))))
                  (when clean
                    (let ((dictate-filler-words fillers))
                      (setq words (dictate--clean-words words (or corrections 'none)))))
                  (append (list :words words :duration (alist-get 'duration data))
                          extra))
              (error (list :error (format "cannot read nemo-speech's words: %s"
                                          (error-message-string err))))))))
    (cl-incf dictate--jobs)
    (dictate--update-mode-line)
    (dictate--to-wav
     ffmpeg file wav
     (lambda (failure)
       (if failure
           (funcall finish (list :error failure))
         (dictate--run
          "dictate-words"
          (cons program (append arguments speaker-arguments))
          (lambda (failure)
            (cond
             ((not failure) (funcall finish (funcall read nil)))
             ((not speakers) (funcall finish (list :error failure)))
             (t
              ;; Without speakers, then.
              (dictate--run "dictate-words" (cons program arguments)
                            (lambda (again)
                              (funcall finish
                                       (if again
                                           (list :error again)
                                         (funcall read (list :speakers-error
                                                             failure)))))))))))))
    nil))

;;;; Recording and short phrases for other packages

;; For a package that records you saying something short and wants the
;; text, such as a language drill: the microphone, and the speech server
;; that keeps the model loaded between phrases.

;;;###autoload
(defun dictate-record (&optional max-seconds)
  "Start recording the microphone, and return the recording.
It goes to a new WAV in a folder only you can read; stop it with
`dictate-record-stop', which gives you the file.  It stops by itself
after MAX-SECONDS, by default `dictate-max-seconds'.  The microphone
and its filter are dictate's (`dictate-select-microphone',
`dictate-audio-filter').  The speech server starts too, so that
`dictate-transcribe-phrase' is quick when you stop."
  (let* ((ffmpeg (dictate--ffmpeg))
         (wav (make-temp-file (expand-file-name "record-" (dictate--audio-directory))
                              nil ".wav"))
         (process
          (make-process
           :name "dictate-record-file"
           :command (append (list ffmpeg "-hide_banner" "-loglevel" "error" "-nostats")
                            (dictate--input-arguments)
                            (list "-t" (number-to-string (or max-seconds dictate-max-seconds))
                                  "-ac" "1" "-ar" "16000")
                            (when (and dictate-audio-filter
                                       (not (string-empty-p dictate-audio-filter)))
                              (list "-af" dictate-audio-filter))
                            (list "-y" wav))
           :connection-type 'pipe
           :noquery t
           :stderr (get-buffer-create " *dictate-record-file*"))))
    (process-put process 'dictate-file wav)
    (when (and (dictate--program t) (dictate--model t))
      (dictate--server-reset-failure)
      (dictate--server-ensure))
    process))

(defun dictate-record-stop (recording)
  "Stop RECORDING, from `dictate-record', and return its WAV file.
Return nil when nothing was recorded, as when the microphone couldn't
be opened.  Delete the file when you are done with it; what is left
is deleted when Emacs exits."
  (let ((wav (process-get recording 'dictate-file)))
    (when (process-live-p recording)
      ;; ffmpeg stops cleanly, finishing the WAV, when it reads q.
      (ignore-errors (process-send-string recording "q"))
      (with-timeout (dictate-stop-timeout (delete-process recording))
        (while (process-live-p recording)
          (accept-process-output recording 0.05))))
    (if (and (zerop (process-exit-status recording))
             (> (or (file-attribute-size (file-attributes wav)) 0) 44))
        wav
      (ignore-errors (delete-file wav))
      nil)))

;;;###autoload
(defun dictate-transcribe-phrase (file callback &rest options)
  "Transcribe the short recording FILE, and give CALLBACK the text.
FILE is any audio ffmpeg reads, such as a WAV from `dictate-record'.
The speech server transcribes it when it is ready, which is quick;
otherwise nemo-speech runs for it alone.  OPTIONS is a plist:

  :language     a code such as \"hu\", or `auto' to let the model
                tell; by default `dictate-language'.
  :corrections  t or nil: make corrections, leave out fillers and
                favour your vocabulary, or give exactly what the model
                heard; by default `dictate-use-corrections'.

CALLBACK is called once with (:text STRING) when it worked, or
\(:error MESSAGE).  Settings are read when you call it.  FILE is left
as it is; the copy made to read it is deleted."
  (setq file (expand-file-name file))
  (unless (file-readable-p file)
    (user-error "Dictate: cannot read %s" file))
  (let* ((ffmpeg (dictate--ffmpeg))
         (language (let ((l (plist-get options :language)))
                     (cond ((memq l '(auto nil)) (if (eq l 'auto) nil dictate-language))
                           ((equal l "auto") nil)
                           (t l))))
         (clean (if (plist-member options :corrections)
                    (plist-get options :corrections)
                  (dictate--clean-up-p)))
         (wav (progn (dictate--program) (dictate--model) (dictate--wav-name)))
         (finish (lambda (result)
                   (ignore-errors (delete-file wav))
                   (funcall callback result))))
    (dictate--to-wav
     ffmpeg file wav
     (lambda (failure)
       (if failure
           (funcall finish (list :error failure))
         (let ((dictate-language language)
               (dictate-use-corrections clean)
               (dictate-punctuation 'model))
           (dictate--transcribe
            wav
            (lambda (text)
              (funcall finish
                       (if text
                           (list :text (if clean
                                           (dictate--apply-corrections
                                            (dictate--remove-fillers text))
                                         text))
                         (list :error "nemo-speech couldn't transcribe it")))))))))
    nil))

;;;###autoload
(defun dictate-speakers (file callback)
  "Tell who speaks when in FILE, in the background, and give CALLBACK the turns.
FILE is any audio or video ffmpeg reads.  CALLBACK is called once with
\(:turns TURNS), each turn a plist (:start SECONDS :end SECONDS :speaker
N), N a number from 1, in order of time; turns may overlap a little.
When it failed: (:error MESSAGE).  The model is
`dictate-diarization-model'.  The audio is kept only while it runs, in
a folder only you can read."
  (setq file (expand-file-name file))
  (unless (file-readable-p file)
    (user-error "Dictate: cannot read %s" file))
  (let* ((ffmpeg (dictate--ffmpeg))
         (program (dictate--program))
         (wav (dictate--wav-name))
         (out (make-temp-file (expand-file-name "speakers-" (dictate--audio-directory))
                              nil ".json"))
         (command (append (list program "diarize" wav "--format" "json" "--force" "-o" out)
                          (when dictate-diarization-model
                            (list "--model" dictate-diarization-model))))
         (finish
          (lambda (result)
            (ignore-errors (delete-file wav))
            (ignore-errors (delete-file out))
            (setq dictate--jobs (max 0 (1- dictate--jobs)))
            (dictate--update-mode-line)
            (funcall callback result)))
         (read
          (lambda ()
            (condition-case err
                (let* ((json-object-type 'alist)
                       (json-array-type 'list)
                       (json-key-type 'symbol)
                       (turns (mapcar (lambda (turn)
                                        (list :start (alist-get 'start turn)
                                              :end (alist-get 'end turn)
                                              :speaker (alist-get 'speaker turn)))
                                      (alist-get 'segments (json-read-file out)))))
                  (list :turns (sort turns (lambda (a b)
                                             (< (plist-get a :start)
                                                (plist-get b :start))))))
              (error (list :error (format "cannot read nemo-speech's speakers: %s"
                                          (error-message-string err))))))))
    (cl-incf dictate--jobs)
    (dictate--update-mode-line)
    (dictate--to-wav ffmpeg file wav
                     (lambda (failure)
                       (if failure
                           (funcall finish (list :error failure))
                         (dictate--run "dictate-speakers" command
                                       (lambda (failure)
                                         (funcall finish
                                                  (if failure
                                                      (list :error failure)
                                                    (funcall read))))))))
    nil))

;;;; Typing in other programs

;; `dictate-desktop' types into the program in front through an IBus
;; input method, ibus/dictate-ibus.py.  Dictate types into a hidden
;; buffer as usual, so spacing, joining and spoken commands work as in
;; Emacs, and then sends the engine what changed: backspaces for what
;; it took back, and the new text.

(defconst dictate--desktop-service "io.github.n0w1ht.Dictate"
  "D-Bus name and interface of dictate's IBus engine.")

(defconst dictate--desktop-path "/io/github/n0w1ht/Dictate"
  "D-Bus object path of dictate's IBus engine.")

(defconst dictate--desktop-buffer " *dictate-desktop*"
  "Buffer holding what `dictate-desktop' typed in the program in front.")

(defconst dictate--desktop-timeout 2000
  "Milliseconds to wait for dictate's IBus engine to answer.
Emacs waits for the answer and does nothing else meanwhile, so this is
short: an engine that does not answer gives an error, not a freeze.")

(defconst dictate--desktop-context 200
  "Characters before the cursor in the program in front to fit text to.")

(declare-function dbus-call-method "dbus")

(defun dictate--desktop-call (method &rest args)
  "Call METHOD of dictate's IBus engine with ARGS, and return its answer."
  (require 'dbus)
  (apply #'dbus-call-method :session dictate--desktop-service
         dictate--desktop-path dictate--desktop-service method
         :timeout dictate--desktop-timeout args))

(defun dictate--desktop-p (session)
  "Return non-nil when SESSION types into the program in front."
  (and (dictate--session-desktop session)
       (eq (marker-buffer (dictate--session-marker session))
           (get-buffer dictate--desktop-buffer))))

(defun dictate--desktop-reset (session before)
  "Start SESSION's text afresh, after BEFORE, the text before the cursor."
  (let ((marker (dictate--session-marker session))
        (line (car (last (split-string before "\n")))))
    (with-current-buffer (marker-buffer marker)
      (erase-buffer)
      (insert (substring line (max 0 (- (length line) dictate--desktop-context))))
      (set-marker marker (point-max))
      (dolist (r (dictate--session-history session))
        (set-marker (car r) nil)
        (set-marker (cdr r) nil))
      (setf (dictate--session-history session) nil
            (dictate--session-period session) nil
            (dictate--session-desktop session) (buffer-string)))))

(defun dictate--desktop-check (session)
  "Start SESSION's text afresh if you typed or went to another window.
The engine counts the keys you press and the windows you go to; when
the count changed since dictate last typed, what dictate typed before
can no longer be taken back, and the next phrase is fitted to the text
before the cursor, when the program tells it."
  (when (dictate--desktop-p session)
    (let* ((context (ignore-errors (dictate--desktop-call "Context")))
           (serial (car context)))
      (unless (and serial (eql serial (dictate--session-desktop-serial session)))
        (dictate--desktop-reset session (or (cadr context) ""))
        (setf (dictate--session-desktop-serial session) serial)))))

(defun dictate--desktop-sync (session)
  "Make the program in front show what SESSION's text is now.
What dictate typed and then changed, such as a full stop taken back,
is deleted with backspaces, and the new text is typed.  When no
program takes it, the text goes to the clipboard instead."
  (when (dictate--desktop-p session)
    (let* ((old (dictate--session-desktop session))
           (new (with-current-buffer (marker-buffer (dictate--session-marker session))
                  (buffer-substring-no-properties (point-min) (point-max))))
           (same (let ((n (compare-strings old nil nil new nil nil)))
                   (if (eq n t) (length old) (1- (abs n)))))
           (erase (- (length old) same))
           (text (substring new same)))
      (unless (and (= erase 0) (string-empty-p text))
        (setf (dictate--session-desktop session) new)
        (unless (ignore-errors (dictate--desktop-call "Type" :uint32 erase text))
          ;; Start afresh with the next phrase; this text was not typed.
          (setf (dictate--session-desktop-serial session) nil)
          (unless (string-empty-p (string-trim text))
            (kill-new (string-trim text))
            (message "Dictate: no program took the text, it is in the clipboard: %s"
                     (string-trim text))))))))

;;;; Commands

;;;###autoload
(defun dictate-desktop ()
  "Dictate into the program in front, or stop.
Each phrase is typed where the cursor is in any program: a browser, a
mail or chat program, a form.  Bind a key in your desktop to run
  emacsclient -e \"(dictate-desktop)\"
and press it in that program; press it again to stop.  The text is
typed by dictate's IBus input method, which must be your input source;
see the manual, (info \"(dictate) Other programs\")."
  (interactive)
  (if dictate--recording
      (dictate-toggle)
    (condition-case err
        (dictate--desktop-call "Context")
      (error
       (dictate--feedback 'failed)
       (user-error "Dictate: the Dictate input source is not running (%s)"
                   (error-message-string err))))
    (dictate--feedback 'done)
    (with-current-buffer (get-buffer-create dictate--desktop-buffer)
      (erase-buffer)
      (dictate--start))
    (setf (dictate--session-desktop dictate--recording) "")
    (dictate--update-mode-line)
    (message "Dictate: speak now, the text goes to the program in front; %s stops"
             (substitute-command-keys "\\[dictate-desktop]"))))

;;;###autoload
(defun dictate-toggle ()
  "Start dictating at point, or stop and type what was said.
When `dictate-live' is non-nil, each phrase is typed after you pause."
  (interactive)
  (if dictate--recording
      (if (dictate--session-stopping dictate--recording)
          (message "Dictate: still stopping, one moment")
        (dictate--stop))
    (when (and buffer-read-only (not (minibufferp)))
      (message "Dictate: this buffer is read-only, the text will go to the kill ring"))
    (dictate--start)))

;;;###autoload
(defun dictate-meeting ()
  "Transcribe a meeting at point as it goes on, or stop.
What the speakers play and what the microphone hears are typed phrase
by phrase, as in live dictation, but nothing said is taken for a
spoken command.  See `dictate-meeting-input-args'."
  (interactive)
  (if dictate--recording
      (dictate-toggle)
    (when (and buffer-read-only (not (minibufferp)))
      (user-error "Dictate: this buffer is read-only; open a note to transcribe into"))
    (dictate--start t)))

;;;###autoload
(defun dictate-cancel ()
  "Stop recording, and throw away what was not typed yet."
  (interactive)
  (if dictate--recording
      (dictate--stop t)
    (message "Dictate: not recording")))

;;;###autoload
(defun dictate-check ()
  "Show what dictation will use, and what is missing."
  (interactive)
  (let* ((ffmpeg (executable-find dictate-ffmpeg-program))
         (program (dictate--program t))
         (version (and program
                       (ignore-errors
                         (string-trim (car (split-string
                                            (dictate--call program "--version")
                                            "\n"))))))
         (model (dictate--model t))
         (mics (and ffmpeg (ignore-errors (dictate--list-microphones))))
         (ok (lambda (v) (if v "OK " "-- "))))
    (with-current-buffer (get-buffer-create "*dictate-check*")
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert "Dictation setup\n\n")
        (insert (funcall ok ffmpeg) "ffmpeg: "
                (or ffmpeg "not found; install it with your package manager") "\n")
        (insert (funcall ok program) "nemo-speech: "
                (if program
                    (concat program (if version (format " (%s)" version) ""))
                  "not found; set dictate-program")
                "\n")
        (insert (funcall ok model) "model: "
                (if model
                    (format "%s (%d MB)" model
                            (/ (or (file-attribute-size (file-attributes model)) 0)
                               1048576))
                  "none; set dictate-model")
                "\n")
        (let ((state (dictate--server-state)))
          (insert (funcall ok (not (eq state 'failed))) "speech server: "
                  (pcase state
                    ('disabled "off (dictate-server is nil)")
                    ('ready (format "running on 127.0.0.1:%d" dictate-server-port))
                    ('starting "starting")
                    ('failed (format "%s; phrases are transcribed one run at a time"
                                     dictate--server-failure))
                    (_ (if (executable-find "curl") "starts when you dictate"
                         "needs curl; install it with your package manager")))
                  "\n"))
        (insert (funcall ok mics) "microphones: "
                (if mics (mapconcat #'car mics ", ") "none found") "\n")
        (insert "    using: " (or dictate-microphone
                                  (and (eq system-type 'windows-nt) mics
                                       (concat (caar mics) " (first found)"))
                                  "the default")
                "\n")
        (let ((player (executable-find dictate-play-program)))
          (insert (funcall ok player) "replay: "
                  (cond ((<= dictate-recent-phrases 0) "off (dictate-recent-phrases is 0)")
                        (player (format "%s, the last %d phrases"
                                        player dictate-recent-phrases))
                        (t (format "%s not found; set dictate-play-program"
                                   dictate-play-program)))
                  "\n"))
        (insert (format "   corrections: %d in dictate-corrections, %d learnt in %s\n\n"
                        (length dictate-corrections)
                        (length (dictate--learned-corrections))
                        (abbreviate-file-name
                         (expand-file-name dictate-corrections-file))))
        (insert (format "Language: %s.  " (or dictate-language "detected")))
        (insert (if (eq dictate-punctuation 'spoken)
                    "Say \"period\" or \"comma\" at the end of a phrase.\n"
                    "The model punctuates; pause longer between sentences.\n"))
        (insert "Press " (substitute-command-keys "\\[dictate-toggle]")
                " to start dictating and again to stop.\n")
        (special-mode))
      (display-buffer (current-buffer)))))

;;;; The manual

(defconst dictate--doc-directory
  (expand-file-name "doc" (file-name-directory (or load-file-name buffer-file-name "")))
  "The folder of dictate's Info manual.")

(declare-function info-initialize "info")
(defvar Info-directory-list)

(defun dictate--add-manual ()
  "Let Info find dictate's manual, so that C-h R dictate shows it."
  (when (file-exists-p (expand-file-name "dictate.info" dictate--doc-directory))
    (info-initialize)
    (add-to-list 'Info-directory-list dictate--doc-directory t)))

(with-eval-after-load 'info (dictate--add-manual))

;;;###autoload
(defun dictate-manual ()
  "Show dictate's manual."
  (interactive)
  (require 'info)
  (dictate--add-manual)
  (info "dictate"))

(provide 'dictate)
;;; dictate.el ends here
