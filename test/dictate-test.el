;;; dictate-test.el --- Tests for dictate.el -*- lexical-binding: t; -*-

;; Run: emacs -Q --batch -L . -l test/dictate-test.el -f ert-run-tests-batch-and-exit
;; The recording tests need ffmpeg; set DICTATE_TEST_WAV to a speech WAV,
;; and DICTATE_TEST_NEMO / DICTATE_TEST_MODEL to run the real nemo-speech.

;;; Code:

(require 'ert)
(require 'json)
(require 'dictate)

;; Tests play no sounds, and leave your dictionary and corrections alone.
;; They start no speech server unless they say so, as one of yours may
;; be listening on the port.
(setq dictate-command-feedback nil
      dictate-dictionary nil
      dictate-corrections-file "/nonexistent/dictate/corrections.eld"
      dictate-server nil)

(defconst dictate-test--dshow-new
  "[dshow @ 000001] \"Integrated Webcam\" (video)
[dshow @ 000001]   Alternative name \"@device_pnp_\\\\?\\usb#vid\"
[dshow @ 000001] \"Microphone Array (Intel® Smart Sound Technology)\" (audio)
[dshow @ 000001]   Alternative name \"@device_cm_{33D9A762}\\wave_{AB12}\"
[dshow @ 000001] \"Headset (Jabra)\" (audio)
[dshow @ 000001]   Alternative name \"@device_cm_{33D9A762}\\wave_{CD34}\"
dummy: Immediate exit requested
")

(defconst dictate-test--dshow-old
  "[dshow @ 0x1] DirectShow video devices (some may be both video and audio devices)
[dshow @ 0x1]  \"Integrated Webcam\"
[dshow @ 0x1]     Alternative name \"@device_pnp_x\"
[dshow @ 0x1] DirectShow audio devices
[dshow @ 0x1]  \"Microphone (Realtek(R) Audio)\"
[dshow @ 0x1]     Alternative name \"@device_cm_{1}\\wave_{2}\"
")

(ert-deftest dictate-test-parse-devices ()
  (should (equal (dictate--parse-dshow-devices dictate-test--dshow-new)
                 '(("Microphone Array (Intel® Smart Sound Technology)"
                    . "@device_cm_{33D9A762}\\wave_{AB12}")
                   ("Headset (Jabra)" . "@device_cm_{33D9A762}\\wave_{CD34}"))))
  (should (equal (dictate--parse-dshow-devices dictate-test--dshow-old)
                 '(("Microphone (Realtek(R) Audio)" . "@device_cm_{1}\\wave_{2}"))))
  (should (null (dictate--parse-dshow-devices "nothing here"))))

(ert-deftest dictate-test-parse-pulse-sources ()
  (should (equal (dictate--parse-pulse-sources "Source #55
\tState: SUSPENDED
\tName: alsa_output.pci-0000_65_00.6.analog-stereo.monitor
\tDescription: Monitor of Family 17h/19h HD Audio Controller Speaker
Source #56
\tName: alsa_input.pci-0000_65_00.6.analog-stereo
\tDescription: Family 17h/19h HD Audio Controller Digital Microphone
Source #80
\tName: alsa_input.usb-Shokz_Loop120-02.mono-fallback
\tDescription: Shokz Loop120 Mono
")
                 '(("Family 17h/19h HD Audio Controller Digital Microphone"
                    . "alsa_input.pci-0000_65_00.6.analog-stereo")
                   ("Shokz Loop120 Mono"
                    . "alsa_input.usb-Shokz_Loop120-02.mono-fallback")))))

(ert-deftest dictate-test-device-argument ()
  (should (equal (dictate--device-argument '("Headset (Jabra)" . "@alt"))
                 "Headset (Jabra)"))
  (should (equal (dictate--device-argument '("Mic (Intel®)" . "@alt")) "@alt"))
  (should (equal (dictate--device-argument '("Mic (Intel®)")) "Mic (Intel®)")))

(ert-deftest dictate-test-input-arguments ()
  (let ((dictate-input-args nil) (dictate-microphone "Headset"))
    (let ((system-type 'windows-nt))
      (should (equal (dictate--input-arguments)
                     '("-f" "dshow" "-i" "audio=Headset"))))
    (let ((system-type 'gnu/linux) (dictate-microphone nil))
      (should (equal (dictate--input-arguments) '("-f" "pulse" "-i" "default"))))
    (let ((system-type 'darwin) (dictate-microphone nil))
      (should (equal (dictate--input-arguments)
                     '("-f" "avfoundation" "-i" ":0"))))
    (let ((dictate-input-args '("-i" "x.wav")))
      (should (equal (dictate--input-arguments) '("-i" "x.wav"))))))

(ert-deftest dictate-test-wav-header ()
  (let ((h (dictate--wav-header 32000)))
    (should (= (length h) 44))
    (should (not (multibyte-string-p h)))
    (should (equal (substring h 0 4) "RIFF"))
    (should (equal (substring h 4 8) (unibyte-string 36 125 0 0)))
    (should (equal (substring h 40 44) (unibyte-string 0 125 0 0)))))

(ert-deftest dictate-test-write-wav ()
  (let ((wav (make-temp-file "dt" nil ".wav")))
    (unwind-protect
        (progn
          (dictate--write-wav (make-string 32001 7) wav) ; odd byte dropped
          (should (= (file-attribute-size (file-attributes wav)) (+ 44 32000)))
          (when (executable-find "ffprobe")
            (let ((out (shell-command-to-string
                        (format "ffprobe -v error -show_entries stream=sample_rate,channels:format=duration -of csv=p=0 %s"
                                (shell-quote-argument wav)))))
              (should (string-match-p "16000,1" out))
              (should (string-match-p "1\\.0" out)))))
      (delete-file wav))))

(ert-deftest dictate-test-clean ()
  (should (equal (dictate--clean " Hello there.\n How are you?\n") "Hello there. How are you?"))
  (should (equal (dictate--clean "[BLANK_AUDIO]\n") ""))
  (should (equal (dictate--clean " (upbeat music)\n") ""))
  (should (equal (dictate--clean " [Music] The heart has four chambers.")
                 "The heart has four chambers."))
  (should (equal (dictate--clean "The drug (an ACE inhibitor) works.")
                 "The drug (an ACE inhibitor) works.")))

(ert-deftest dictate-test-fit ()
  ;; Start of a line: as it was recognized.
  (should (equal (dictate--fit "The heart." nil nil t) "The heart."))
  ;; After a full stop and a space.
  (should (equal (dictate--fit "The heart." ?. nil t) "The heart."))
  ;; After a full stop without a space: add one.
  (should (equal (dictate--fit "The heart." ?. nil nil) " The heart."))
  ;; Mid-sentence: lower case, space added.
  (should (equal (dictate--fit "Stroke volume." ?s nil nil) " stroke volume."))
  (should (equal (dictate--fit "Stroke volume." ?, nil t) "stroke volume."))
  ;; I and acronyms keep their capitals.
  (should (equal (dictate--fit "I think so." ?d nil t) "I think so."))
  (should (equal (dictate--fit "ACE inhibitors." ?d nil t) "ACE inhibitors."))
  ;; Before more text: no full stop, space after.
  (should (equal (dictate--fit "Cardiac output" ?e ?i t) "cardiac output "))
  (should (equal (dictate--fit "Cardiac output." ?e ?i t) "cardiac output "))
  ;; Before a new sentence: keep the full stop.
  (should (equal (dictate--fit "One." ?. ?\s t ?T) "One."))
  (should (equal (dictate--fit "One." ?. ?\s t ?t) "One"))
  ;; Before punctuation: no space.
  (should (equal (dictate--fit "cardiac output" ?e ?. t) "cardiac output"))
  ;; After an open bracket: no space.
  (should (equal (dictate--fit "Cardiac output" ?\( ?\) nil) "Cardiac output")))

(defun dictate-test--session (pos &rest args)
  "Return a session inserting at POS in the current buffer."
  (apply #'dictate--session-create :marker (copy-marker pos) args))

(ert-deftest dictate-test-insert ()
  (with-temp-buffer
    (insert "Heart rate times  equals cardiac output.")
    (goto-char 18)
    (let ((session (dictate-test--session 18)))
      (dictate--insert "Stroke volume." session)
      (should (equal (buffer-string)
                     "Heart rate times stroke volume equals cardiac output."))
      (should (= (point) 31))
      (should (= (dictate--session-marker session) 31)))))

(ert-deftest dictate-test-insert-point-elsewhere ()
  (with-temp-buffer
    (insert "One. ")
    (let ((session (dictate-test--session (point-max))))
      (insert "Typed meanwhile.")
      (goto-char (point-max))
      (dictate--insert "Two." session)
      (should (equal (buffer-string) "One. Two. Typed meanwhile."))
      (should (= (point) (point-max))))))

(ert-deftest dictate-test-insert-phrases ()
  ;; Phrases follow each other; a full stop that ended a phrase is
  ;; taken back when the next phrase carries on the sentence.
  (with-temp-buffer
    (insert "Notes: ")
    (let ((session (dictate-test--session (point-max) :live t)))
      (dictate--insert "The heart pumps." session)
      (dictate--insert "blood to the lungs." session)
      (should (equal (buffer-string) "Notes: The heart pumps blood to the lungs."))
      (dictate--insert "Then it returns." session)
      (should (equal (buffer-string)
                     "Notes: The heart pumps blood to the lungs. Then it returns."))
      (should (= (point) (point-max))))))

(ert-deftest dictate-test-insert-keeps-typed-full-stop ()
  ;; A full stop the user typed is never removed; a new sentence follows.
  (with-temp-buffer
    (insert "Done.")
    (let ((session (dictate-test--session (point-max) :live t)))
      (dictate--insert "and more." session)
      (should (equal (buffer-string) "Done. And more.")))))

(ert-deftest dictate-test-insert-without-punctuation ()
  ;; With `spoken' punctuation the model writes lower case without
  ;; punctuation: "period" at the end of a phrase types it, and the next
  ;; sentence gets a capital.
  (with-temp-buffer
    (let ((session (dictate-test--session 1 :live t)))
      (dictate--insert "the patient has chest pain" session)
      (dictate--insert "and shortness of breath period" session)
      (dictate--insert "she is fine comma" session)
      (dictate--insert "i think question mark" session)
      (dictate--insert "new line" session)
      (dictate--insert "next" session)
      (should (equal (buffer-string)
                     "The patient has chest pain and shortness of breath. She is fine, i think?\nNext")))))

(ert-deftest dictate-test-join-after-short-pause ()
  ;; The model ends every phrase with a full stop and starts each with a
  ;; capital.  After a short pause the sentence goes on; after a long
  ;; one a new sentence starts.
  (let ((dictate-sentence-pause 1.5))
    (with-temp-buffer
      (let ((session (dictate-test--session 1 :live t)))
        (dictate--insert "The patient reports chest pain." session nil)
        (dictate--insert "And shortness of breath since." session 0.9)
        (dictate--insert "Yesterday." session 0.8)
        (should (equal (buffer-string)
                       "The patient reports chest pain and shortness of breath since yesterday."))
        (dictate--insert "She is stable." session 2.4)
        (should (equal (buffer-string)
                       "The patient reports chest pain and shortness of breath since yesterday. She is stable."))
        ;; I and acronyms keep their capitals when joined.
        (dictate--insert "I ordered an ECG." session 0.8)
        (dictate--insert "ECG was normal." session 0.8)
        (should (string-suffix-p "She is stable I ordered an ECG ECG was normal."
                                 (buffer-string)))))))

(ert-deftest dictate-test-join-keeps-other-marks ()
  ;; Only a full stop is taken back, never a question mark, and never a
  ;; full stop that was spoken.
  (let ((dictate-sentence-pause 1.5))
    (with-temp-buffer
      (let ((session (dictate-test--session 1 :live t)))
        (dictate--insert "Is she stable?" session nil)
        (dictate--insert "Yes." session 0.8)
        (should (equal (buffer-string) "Is she stable? Yes."))
        (dictate--insert "Chest pain period." session 2.0)
        (dictate--insert "Then nothing." session 0.8)
        (should (equal (buffer-string) "Is she stable? Yes. Chest pain. Then nothing."))))))

(ert-deftest dictate-test-join-off ()
  (let ((dictate-sentence-pause nil))
    (with-temp-buffer
      (let ((session (dictate-test--session 1 :live t)))
        (dictate--insert "The heart pumps." session nil)
        (dictate--insert "Blood." session 0.8)
        (should (equal (buffer-string) "The heart pumps. Blood."))
        ;; A phrase the model starts in lower case still goes on.
        (dictate--insert "to the lungs." session 3.0)
        (should (equal (buffer-string) "The heart pumps. Blood to the lungs."))))))

(ert-deftest dictate-test-no-double-punctuation ()
  ;; A spoken mark replaces the one the model just wrote.
  (with-temp-buffer
    (let ((session (dictate-test--session 1 :live t)))
      (dictate--insert "Chest pain." session nil)
      (dictate--insert "Period." session 0.8)
      (should (equal (buffer-string) "Chest pain."))
      (dictate--insert "Is she stable question mark?" session 2.0)
      (should (equal (buffer-string) "Chest pain. Is she stable?"))
      (dictate--insert "Heart rate." session 2.0)
      (dictate--insert "Comma." session 0.8)
      (dictate--insert "Blood pressure." session 0.8)
      (should (equal (buffer-string)
                     "Chest pain. Is she stable? Heart rate, blood pressure."))))
  ;; A mark the user typed is left alone.
  (with-temp-buffer
    (insert "Typed.")
    (let ((session (dictate-test--session (point-max) :live t)))
      (dictate--insert "Period." session nil)
      (should (equal (buffer-string) "Typed..")))))

(ert-deftest dictate-test-new-paragraph-keeps-full-stop ()
  (with-temp-buffer
    (let ((session (dictate-test--session 1 :live t)))
      (dictate--insert "The patient is stable. New paragraph. Plan is discharge." session nil)
      (should (equal (buffer-string) "The patient is stable.\n\nPlan is discharge.")))))

(ert-deftest dictate-test-split-end ()
  (should (equal (dictate--parse-commands "chest pain period")
                 '("chest pain" (command . "."))))
  (should (equal (dictate--parse-commands "is it, question mark.")
                 '("is it" (command . "?"))))
  (should (equal (dictate--parse-commands "pain full stop new line next")
                 '("pain" (command . ".") (command . "\n") "next")))
  ;; Only at the end, and colon only on its own.
  (should (equal (dictate--parse-commands "a period of rest")
                 '("a period of rest")))
  (should (equal (dictate--parse-commands "the large colon")
                 '("the large colon"))))

(ert-deftest dictate-test-clean-spoken ()
  ;; Without the model's capitals, the pronoun i is still written I.
  (let ((dictate-punctuation 'spoken))
    (should (equal (dictate--clean "so i think i'm sure i'd go in it\n")
                   "so I think I'm sure I'd go in it"))
    (should (equal (dictate--clean "vitamin is") "vitamin is")))
  (let ((dictate-punctuation 'model))
    (should (equal (dictate--clean "a vitamin i think") "a vitamin i think"))))

(ert-deftest dictate-test-insert-read-only ()
  (let ((kill-ring nil))
    (with-temp-buffer
      (insert "fixed")
      (setq buffer-read-only t)
      (let ((session (dictate-test--session 1 :live t)))
        (dictate--insert "Copied text." session)
        (dictate--insert "More text." session))
      (should (equal (buffer-string) "fixed"))
      (should (equal (car kill-ring) "Copied text. More text."))
      (should (= (length kill-ring) 1)))))

(ert-deftest dictate-test-insert-nothing ()
  (with-temp-buffer
    (dictate--insert "" (dictate-test--session 1))
    (dictate--insert nil (dictate-test--session 1))
    (should (equal (buffer-string) ""))))

(ert-deftest dictate-test-remove-fillers ()
  (let ((dictate-filler-words '("um" "uh" "er" "erm" "hmm" "mm")))
    (should (equal (dictate--remove-fillers "Um, the patient is stable.")
                   "The patient is stable."))
    (should (equal (dictate--remove-fillers "So, um, the patient") "So the patient"))
    (should (equal (dictate--remove-fillers "The pain is, uh, sharp.")
                   "The pain is sharp."))
    (should (equal (dictate--remove-fillers "Hmm.") ""))
    ;; Whole words only.
    (should (equal (dictate--remove-fillers "An umbrella, erm, yes") "An umbrella yes"))
    (should (equal (dictate--remove-fillers "Mm. Then he left.") "Then he left."))
    (let ((dictate-filler-words nil))
      (should (equal (dictate--remove-fillers "Um, the patient.") "Um, the patient.")))))

(ert-deftest dictate-test-transcript-fillers ()
  ;; Fillers leave file transcripts too, with no corrections set;
  ;; subtitle numbers and times are left alone.
  (let ((file (make-temp-file "dictate-transcript" nil ".srt"))
        (dictate-corrections nil)
        (dictate-corrections-file "/nonexistent/corrections.eld")
        (dictate--file-corrections nil))
    (unwind-protect
        (progn
          (write-region "1\n00:00:00,000 --> 00:00:02,000\nUm, hello there.\n" nil file)
          (dictate--correct-transcript file)
          (should (equal (with-temp-buffer (insert-file-contents file) (buffer-string))
                         "1\n00:00:00,000 --> 00:00:02,000\nHello there.\n")))
      (delete-file file))))

(ert-deftest dictate-test-fillers-keep-clinical-words ()
  ;; Millimetres, the ER, myeloma and abbreviations are not fillers.
  (let ((dictate-filler-words (default-value 'dictate-filler-words)))
    (dolist (text '("A 5 mm lesion." "Sent to the ER." "ER-positive breast cancer."
                    "Known MM, on treatment." "Uveal melanoma (UM)."
                    "Lesion 3 mm, irregular."))
      (should (equal (dictate--remove-fillers text) text))))
  ;; Even when you add "mm" yourself, a number keeps its unit.
  (let ((dictate-filler-words '("mm" "um")))
    (should (equal (dictate--remove-fillers "A 5 mm lesion.") "A 5 mm lesion."))
    (should (equal (dictate--remove-fillers "Mm, yes.") "Yes."))
    (should (equal (dictate--remove-fillers "Um-hmm, fine.") "Um-hmm, fine."))))

(ert-deftest dictate-test-fillers-before-commands ()
  ;; "Um, new line" is the command: the filler goes first.
  (with-temp-buffer
    (let ((session (dictate-test--session 1 :live t)))
      (dictate--insert (dictate--process-text "Um, new line.") session)
      (should (equal (buffer-string) "\n")))))

(ert-deftest dictate-test-parse-commands ()
  (should (equal (dictate--parse-commands "New line.") '((command . "\n"))))
  (should (equal (dictate--parse-commands " newline") '((command . "\n"))))
  (should (equal (dictate--parse-commands "Delete that.")
                 '((command . dictate-delete-last))))
  (should (equal (dictate--parse-commands "Second point, new line, third point.")
                 '("Second point" (command . "\n") "third point.")))
  (should (equal (dictate--parse-commands "One new paragraph two new line three")
                 '("One" (command . "\n\n") "two" (command . "\n") "three")))
  ;; Only commands marked ANYWHERE are found inside a phrase.
  (should (equal (dictate--parse-commands "The colon absorbs water.")
                 '("The colon absorbs water.")))
  (should (equal (dictate--parse-commands "Colon.") '((command . ":"))))
  ;; Words that merely contain a command are left alone.
  (should (equal (dictate--parse-commands "A pipeline renewal stays.")
                 '("A pipeline renewal stays."))))

(ert-deftest dictate-test-brackets-and-quotes ()
  (with-temp-buffer
    (let ((session (dictate-test--session 1 :live t)))
      (dictate--insert "Chest pain open paren see above close paren today." session)
      (should (equal (buffer-string) "Chest pain (see above) today."))
      (dictate--insert "He said open quote no close quote and left." session)
      (should (equal (buffer-string)
                     "Chest pain (see above) today. He said \"no\" and left."))))
  (with-temp-buffer
    (let ((session (dictate-test--session 1 :live t)))
      (dictate--insert "Worse em dash much worse." session)
      (should (equal (buffer-string) "Worse—much worse."))))
  (with-temp-buffer
    (let ((session (dictate-test--session 1 :live t)))
      (dictate--insert "Wait dot dot dot then." session)
      (should (equal (buffer-string) "Wait… then."))))
  ;; At the start of a line, an opening mark gets no space before it.
  (with-temp-buffer
    (let ((session (dictate-test--session 1 :live t)))
      (dictate--insert "New line, open paren, see above, close paren." session)
      (should (equal (buffer-string) "\n(see above)")))))

(ert-deftest dictate-test-literal ()
  (let ((dictate-literal-word "literal"))
    (with-temp-buffer
      (let ((session (dictate-test--session 1 :live t)))
        (dictate--insert "Last menstrual literal period." session)
        (should (equal (buffer-string) "Last menstrual period."))))
    (with-temp-buffer
      (let ((session (dictate-test--session 1 :live t)))
        (dictate--insert "A literal new line." session)
        (should (equal (buffer-string) "A new line."))))
    (with-temp-buffer
      (let ((session (dictate-test--session 1 :live t)))
        (dictate--insert "Literal new line." session)
        (should (equal (buffer-string) "New line."))))
    ;; Before words that are not a command, "literal" is just a word.
    (with-temp-buffer
      (let ((session (dictate-test--session 1 :live t)))
        (dictate--insert "A literal translation." session)
        (should (equal (buffer-string) "A literal translation."))))
    (should-not (member '(command . ",")
                        (dictate--parse-commands "say literal comma here"))))
  (let ((dictate-literal-word nil))
    (with-temp-buffer
      (let ((session (dictate-test--session 1 :live t)))
        (dictate--insert "A literal new line." session)
        (should (equal (buffer-string) "A literal\n"))))))

(ert-deftest dictate-test-undo-per-phrase ()
  ;; One C-/ takes back one phrase, with what was done to fit it in.
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "Notes:")
    (undo-boundary)
    (let ((session (dictate-test--session (point-max) :live t)))
      (dictate--insert "The heart pumps." session)
      (dictate--insert "blood to the lungs." session) ; takes back a full stop
      (dictate--insert "New line." session)
      (let ((last-command nil)) (undo))
      (should (equal (buffer-string) "Notes: The heart pumps blood to the lungs."))
      (let ((last-command 'undo)) (undo))
      (should (equal (buffer-string) "Notes: The heart pumps."))
      (let ((last-command 'undo)) (undo))
      (should (equal (buffer-string) "Notes:")))))

;;;; Headings and lists

;; markdown-mode is a package of its own; a stand-in will do.
(unless (fboundp 'markdown-mode)
  (define-derived-mode markdown-mode text-mode "Markdown"
    "Stand-in for markdown-mode, for the tests."))

(defun dictate-test--dictate (mode start &rest phrases)
  "Dictate PHRASES at the end of a MODE buffer holding START.
Return the buffer's text."
  (with-temp-buffer
    (funcall mode)
    (insert start)
    (let ((session (dictate-test--session (point-max) :live t)))
      (dolist (phrase phrases) (dictate--insert phrase session))
      (buffer-string))))

(ert-deftest dictate-test-org-heading ()
  (should (equal (dictate-test--dictate #'org-mode "* Visit\nSeen today."
                                        "New heading plan.")
                 "* Visit\nSeen today.\n* Plan\n"))
  (should (equal (dictate-test--dictate #'org-mode "* Visit\nSeen today."
                                        "New heading plan." "Follow up in two weeks.")
                 "* Visit\nSeen today.\n* Plan\nFollow up in two weeks."))
  (should (equal (dictate-test--dictate #'org-mode "* Visit\nSeen today."
                                        "New heading plan." "Follow up in two weeks."
                                        "New subheading meds.")
                 "* Visit\nSeen today.\n* Plan\nFollow up in two weeks.\n** Meds\n")))

(ert-deftest dictate-test-heading-alone ()
  ;; Said on its own, the next phrase is the heading.
  (should (equal (dictate-test--dictate #'org-mode "* Visit\n"
                                        "New heading." "Plan." "Review labs.")
                 "* Visit\n* Plan\nReview labs.")))

(ert-deftest dictate-test-heading-mid-phrase ()
  (should (equal (dictate-test--dictate #'org-mode "* A\n"
                                        "That is all, new heading plan.")
                 "* A\nThat is all,\n* Plan\n")))

(ert-deftest dictate-test-org-items ()
  (should (equal (dictate-test--dictate #'org-mode "" "New item buy milk.")
                 "- Buy milk"))
  (should (equal (dictate-test--dictate #'org-mode "" "New item buy milk." "and eggs.")
                 "- Buy milk and eggs."))
  ;; Two in one phrase.
  (should (equal (dictate-test--dictate #'org-mode "" "New item buy milk."
                                        "New item call mum, new checkbox pharmacy.")
                 "- Buy milk\n- Call mum\n- [ ] Pharmacy"))
  ;; A new item in a nested list keeps its indentation.
  (should (equal (dictate-test--dictate #'org-mode "- A\n  - b" "New item c.")
                 "- A\n  - b\n  - C")))

(ert-deftest dictate-test-markdown-heading ()
  (should (equal (dictate-test--dictate #'markdown-mode "# Notes\nText."
                                        "New subheading plan.")
                 "# Notes\nText.\n## Plan\n")))

(ert-deftest dictate-test-heading-other-mode ()
  ;; Outside Org and Markdown, the words are typed.
  (should (equal (dictate-test--dictate #'text-mode "" "New heading plan.")
                 "New heading plan.")))

(ert-deftest dictate-test-heading-read-only ()
  (let ((kill-ring nil) (kill-ring-yank-pointer nil))
    (with-temp-buffer
      (org-mode)
      (setq buffer-read-only t)
      (let ((session (dictate-test--session 1 :live t)))
        (dictate--insert "New item buy milk." session)
        (should (equal (buffer-string) ""))
        (should (string-match-p "new item buy milk"
                                (downcase (current-kill 0 t))))))))

(ert-deftest dictate-test-heading-delete-that ()
  (should (equal (dictate-test--dictate #'org-mode "* A\n"
                                        "New heading plan." "Delete that.")
                 "* A\n")))

(ert-deftest dictate-test-literal-heading ()
  (should (equal (dictate-test--dictate #'org-mode "" "A literal new item on the menu.")
                 "A new item on the menu.")))

(ert-deftest dictate-test-text-commands-with-rest ()
  ;; Your own `rest' and `t' commands work beside headings and items.
  (let ((dictate-commands (append '(("add a task" ignore rest) ("kolon" ":" t))
                                  (default-value 'dictate-commands))))
    (should (eq (car (car (dictate--parse-commands "Add a task call pharmacy.")))
                'rest))
    (should (member '(command . ":") (dictate--parse-commands "x kolon y")))
    (should (eq (car (car (dictate--parse-commands "New item x."))) 'text))))

(ert-deftest dictate-test-rest-command-before-item ()
  ;; A phrase that starts with your own `rest' command is that command,
  ;; even when "new item" is said in it.
  (let ((dictate-commands (append '(("add a task" ignore rest))
                                  (default-value 'dictate-commands))))
    (should (equal (dictate--parse-commands "Add a task new item buy milk.")
                   '((rest "add a task" ignore "new item buy milk"))))))

(ert-deftest dictate-test-commands-inside-item ()
  ;; Commands said after "new item" are carried out, not typed.
  (should (equal (dictate-test--dictate
                  #'org-mode "" "New item aspirin open paren 81 mg close paren.")
                 "- Aspirin (81 mg)"))
  (let ((dictate-commands (append '(("comma" "," t) ("kolon" ":" t))
                                  (default-value 'dictate-commands))))
    (should (equal (dictate-test--dictate #'org-mode "" "Plan kolon new item x comma y.")
                   "Plan:\n- X, y."))))

(ert-deftest dictate-test-heading-flag-cleared ()
  ;; "New heading" taken back with "delete that" leaves the next phrase alone.
  (should (equal (dictate-test--dictate #'org-mode "* Visit\n"
                                        "New heading." "Delete that." "Seen today.")
                 "* Visit\nSeen today."))
  ;; So does a command in between.
  (should (equal (dictate-test--dictate #'org-mode "* Visit\n"
                                        "New heading." "New line." "Seen today.")
                 "* Visit\n* \nSeen today.")))

(ert-deftest dictate-test-commands-in-buffer ()
  (with-temp-buffer
    (let ((session (dictate-test--session 1 :live t)))
      (dolist (phrase '("First point." "New line." "Second point, new line, third point."
                        "New paragraph." "the end" "Comma." "really" "Full stop."))
        (dictate--insert phrase session))
      (should (equal (buffer-string)
                     "First point.\nSecond point\nThird point.\n\nThe end, really."))
      (should (= (point) (point-max))))))

(ert-deftest dictate-test-delete-that ()
  (with-temp-buffer
    (insert "Notes:")
    (let ((session (dictate-test--session (point-max) :live t)))
      (dictate--insert "The heart pumps." session)
      (dictate--insert "Wrong words here." session)
      (dictate--insert "Delete that." session)
      (should (equal (buffer-string) "Notes: The heart pumps."))
      (dictate--insert "It has four chambers." session)
      (should (equal (buffer-string) "Notes: The heart pumps. It has four chambers."))
      ;; Each delete goes one phrase further back.
      (dictate--insert "Scratch that." session)
      (dictate--insert "Undo." session)
      (should (equal (buffer-string) "Notes:"))
      (dictate--insert "Delete that." session)
      (should (equal (buffer-string) "Notes:")))))

(ert-deftest dictate-test-stop-dictating ()
  (let* ((stopped nil)
         (dictate--recording (dictate--session-create :live t)))
    (cl-letf (((symbol-function 'dictate--stop) (lambda (&rest _) (setq stopped t))))
      (with-temp-buffer
        (let ((session (dictate-test--session 1 :live t)))
          (dictate--insert "Stop dictating." session)
          (should stopped)
          (should (equal (buffer-string) "")))))))

(ert-deftest dictate-test-own-command ()
  (let ((dictate-commands '(("heading" (lambda () (insert "\n* "))))))
    (with-temp-buffer
      (insert "Text.")
      (let ((session (dictate-test--session (point-max) :live t)))
        (dictate--insert "Heading." session)
        (dictate--insert "Kidney" session)
        (should (equal (buffer-string) "Text.\n* Kidney"))))))

(ert-deftest dictate-test-commands-read-only ()
  (let ((kill-ring nil))
    (with-temp-buffer
      (setq buffer-read-only t)
      (let ((session (dictate-test--session 1 :live t)))
        (dictate--insert "One." session)
        (dictate--insert "New line." session)
        (dictate--insert "Two." session))
      (should (equal (car kill-ring) "One.\nTwo.")))))

(ert-deftest dictate-test-parse-rest-commands ()
  (let ((dictate-commands (cons '("add a task" ignore rest) dictate-commands)))
    (should (equal (dictate--parse-commands "Add a task, call the pharmacy.")
                   '((rest "add a task" ignore "call the pharmacy"))))
    (should (equal (dictate--parse-commands "Add a task. Call the pharmacy?")
                   '((rest "add a task" ignore "Call the pharmacy?"))))
    ;; On its own, or not at the start, the words are just text.
    (should (equal (dictate--parse-commands "Add a task.") '("Add a task.")))
    (should (equal (dictate--parse-commands "Then add a task for it.")
                   '("Then add a task for it.")))
    ;; Commands found anywhere are left in the text for the function.
    (should (equal (dictate--parse-commands "Add a task new line here")
                   '((rest "add a task" ignore "new line here"))))))

(ert-deftest dictate-test-rest-command ()
  (let* ((got nil)
         (dictate-commands
          (cons (list "look up" (lambda (s) (push (cons s (current-buffer)) got)) 'rest)
                dictate-commands))
         ;; It runs where you are, not where dictation types.
         (here (window-buffer (selected-window))))
    (with-temp-buffer
      (insert "Notes:")
      (let ((session (dictate-test--session (point-max) :live t)))
        (dictate--insert "Look up apixaban dosing." session)
        (should (equal got (list (cons "apixaban dosing" here))))
        (should (equal (buffer-string) "Notes:"))
        (dictate--insert "The heart pumps." session)
        (should (equal (buffer-string) "Notes: The heart pumps."))))))

(ert-deftest dictate-test-rest-command-error ()
  (let ((dictate-commands (cons (list "look up" (lambda (_) (error "Offline")) 'rest)
                                dictate-commands)))
    (with-temp-buffer
      (let ((session (dictate-test--session 1 :live t)))
        (dictate--insert "Look up troponin." session)
        (dictate--insert "Still typing." session)
        (should (equal (buffer-string) "Still typing."))))))

(ert-deftest dictate-test-mark-here ()
  (let ((old (generate-new-buffer "dictate-old"))
        (new (generate-new-buffer "dictate-new")))
    (unwind-protect
        (save-window-excursion
          (with-current-buffer old (insert "Old."))
          (with-current-buffer new (insert "Before after"))
          (let ((session (with-current-buffer old
                           (dictate-test--session (point-max) :live t))))
            (dictate--insert "Kept here." session)
            ;; The user moves to another buffer and says "voice mark".
            (set-window-buffer (selected-window) new)
            (set-window-point (selected-window) 8)
            (dictate--insert "Voice mark." session)
            (dictate--insert "in between" session)
            (should (equal (with-current-buffer old (buffer-string)) "Old. Kept here."))
            (should (equal (with-current-buffer new (buffer-string))
                           "Before in between after"))
            ;; Typed from the keyboard, between phrases.
            (with-current-buffer new (goto-char (point-max)))
            (set-window-point (selected-window) (with-current-buffer new (point-max)))
            (let ((dictate--recording session))
              (with-current-buffer new (dictate-mark-here))
              ;; Other buffers' mode lines say where the text goes.
              (with-current-buffer old
                (should (string-match-p "→ dictate-new" (dictate--mode-line-string))))
              (with-current-buffer new
                (should-not (string-match-p "→" (dictate--mode-line-string)))))
            (dictate--insert "The end." session)
            (should (equal (with-current-buffer new (buffer-string))
                           "Before in between after the end."))
            ;; "Delete that" still goes back phrase by phrase.
            (dictate--insert "Delete that." session)
            (should (equal (with-current-buffer new (buffer-string))
                           "Before in between after"))))
      (kill-buffer old)
      (kill-buffer new))))

(ert-deftest dictate-test-mark-here-not-dictating ()
  (let ((dictate--recording nil))
    (should-error (dictate-mark-here) :type 'user-error))
  (let ((dictate--recording (dictate--session-create :meeting t :marker (point-marker))))
    (should-error (dictate-mark-here) :type 'user-error)))

(ert-deftest dictate-test-find-program-and-model ()
  (let* ((dir (make-temp-file "dictate-nemo" t))
         (dictate-nemo-directory dir)
         (dictate-program nil)
         (dictate-model nil)
         (dictate--program-cache nil)
         (exec-path nil))
    (unwind-protect
        (progn
          (should-not (dictate--program t))
          (should-error (dictate--model) :type 'user-error)
          ;; Two releases unpacked side by side: the newest is used.
          (let ((old (expand-file-name "nemo-speech-0.2.0-linux-x86_64-vulkan/bin/nemo-speech" dir))
                (new (expand-file-name "nemo-speech-0.10.0-linux-x86_64-vulkan/bin/nemo-speech" dir))
                (models (expand-file-name "models" dir)))
            (dolist (exe (list old new))
              (make-directory (file-name-directory exe) t)
              (write-region "" nil exe)
              (set-file-modes exe #o755))
            ;; A folder with a similar name is not taken for the program.
            (make-directory (expand-file-name "nemo-speech-0.10.0-linux-x86_64-vulkan/include/nemo-speech" dir) t)
            (make-directory models)
            (let ((m1 (expand-file-name "orukeet-v0.1.0-f16.gguf" models))
                  (m2 (expand-file-name "orukeet-v0.2.0-f16.gguf" models)))
              (write-region "" nil m1)
              (set-file-times m1 (time-subtract nil 100))
              (write-region "" nil m2)
              (should (equal (dictate--program) new))
              (should (equal (dictate--model) m2))
              (let ((dictate-model m1))
                (should (equal (dictate--model) m1))))))
      (delete-directory dir t))))

(ert-deftest dictate-test-arguments ()
  (let ((dictate-model "/m/orukeet.gguf")
        (dictate-language "en")
        (dictate-punctuation 'model)
        (dictate-device nil)
        (dictate-vocabulary nil)
        (dictate-extra-args nil))
    (should (equal (dictate--arguments "/t/a.wav")
                   '("transcribe" "/t/a.wav" "--model" "/m/orukeet.gguf"
                     "--no-warmup" "--language" "en")))
    (let ((dictate-language nil)
          (dictate-punctuation 'spoken)
          (dictate-device "cpu")
          (dictate-vocabulary '("troponin" "Takotsubo"))
          (dictate-extra-args '("--threads" "4")))
      (should (equal (dictate--arguments "/t/a.wav")
                     '("transcribe" "/t/a.wav" "--model" "/m/orukeet.gguf"
                       "--no-warmup" "--no-punctuation" "--device" "cpu"
                       "--speech-context" "troponin"
                       "--speech-context" "Takotsubo"
                       "--threads" "4"))))))

(ert-deftest dictate-test-mode-line ()
  (let ((global-mode-string nil) (dictate--recording nil) (dictate--jobs 0))
    (dictate--update-mode-line)
    (should-not (member dictate--mode-line global-mode-string))
    (setq dictate--recording (dictate--session-create))
    (dictate--update-mode-line)
    (should (member dictate--mode-line global-mode-string))
    (should (string-match-p "Dictating" (dictate--mode-line-string)))
    (setf (dictate--session-live dictate--recording) t)
    (should (string-match-p "Listening" (dictate--mode-line-string)))
    (setf (dictate--session-frames dictate--recording) (list "x"))
    (should (string-match-p "Hearing" (dictate--mode-line-string)))
    (setq dictate--recording nil dictate--jobs 1)
    (should (string-match-p "Transcribing" (dictate--mode-line-string)))
    (setq dictate--jobs 0)
    (dictate--update-mode-line)
    (should-not (member dictate--mode-line global-mode-string))))

;;;; Pause detection

(defun dictate-test--frames (level seconds)
  "Return SECONDS of frames whose samples alternate between +LEVEL and -LEVEL."
  (let* ((lo (logand level 255)) (hi (logand (ash level -8) 255))
         (neg (logand (- 65536 level) 65535))
         (frame (apply #'unibyte-string
                       (apply #'append
                              (make-list 160 (list lo hi (logand neg 255)
                                                   (ash neg -8)))))))
    (make-list (round (* seconds 50)) frame)))

(defun dictate-test--feed (frames)
  "Feed FRAMES to a live session; return the phrases cut, in seconds."
  (let* ((phrases nil)
         (session (dictate--session-create :live t)))
    (cl-letf (((symbol-function 'dictate--enqueue)
               (lambda (_s data &optional _gap) (push (/ (length data) 32000.0) phrases))))
      ;; Arrive in uneven chunks, as from a pipe.
      (let ((data (apply #'concat frames)) (i 0))
        (while (< i (length data))
          (let ((j (min (length data) (+ i 1000 (random 3000)))))
            (dictate--receive session (substring data i j))
            (setq i j))))
      (dictate--end-phrase session))
    (nreverse phrases)))

(ert-deftest dictate-test-gaps ()
  ;; Each phrase is queued with the quiet before it; the first has none.
  (let ((dictate-live-pause 0.7) (dictate-live-min-speech 0.3)
        (dictate-live-max-phrase 25) (dictate-live-sensitivity 3.0)
        (dictate-live-min-level 150)
        (gaps nil)
        (session (dictate--session-create :live t)))
    (cl-letf (((symbol-function 'dictate--enqueue)
               (lambda (_s _data &optional gap) (push gap gaps))))
      (dolist (f (append (dictate-test--frames 40 1.0)
                         (dictate-test--frames 3000 1.0)
                         (dictate-test--frames 40 0.9)
                         (dictate-test--frames 3000 1.0)
                         (dictate-test--frames 40 2.5)
                         (dictate-test--frames 3000 1.0)
                         (dictate-test--frames 40 1.0)))
        (dictate--frame session f)))
    (setq gaps (nreverse gaps))
    (should (= (length gaps) 3))
    (should (null (car gaps)))
    (should (< 0.85 (nth 1 gaps) 0.95))
    (should (< 2.45 (nth 2 gaps) 2.55))))

(ert-deftest dictate-test-frame-level ()
  (should (= (dictate--frame-level (car (dictate-test--frames 1000 0.02))) 1000))
  (should (= (dictate--frame-level (car (dictate-test--frames 0 0.02))) 0)))

(ert-deftest dictate-test-pauses-split-phrases ()
  (let ((dictate-live-pause 0.7) (dictate-live-min-speech 0.3)
        (dictate-live-max-phrase 25) (dictate-live-sensitivity 3.0)
        (dictate-live-min-level 150))
    (let ((phrases (dictate-test--feed
                    (append (dictate-test--frames 40 1.0)
                            (dictate-test--frames 3000 1.5)
                            (dictate-test--frames 40 0.4) ; short gap: same phrase
                            (dictate-test--frames 3000 1.0)
                            (dictate-test--frames 40 1.0)
                            (dictate-test--frames 3000 0.1) ; a click: dropped
                            (dictate-test--frames 40 1.0)
                            (dictate-test--frames 3000 2.0)))))
      (should (= (length phrases) 2))
      ;; 1.0 s before + 1.5 + 0.4 + 1.0 + 0.7 s pause
      (should (< 4.5 (car phrases) 4.7))
      ;; The rest, click included, goes with the last phrase, which is
      ;; still open at the end and is sent then: nothing is lost.
      (should (< 3.3 (cadr phrases) 3.5))
      (should (< 7.9 (apply #'+ phrases) 8.1)))))

(ert-deftest dictate-test-long-quiet-is-left-out ()
  ;; Only `dictate-live-max-gap' seconds of quiet go with a phrase.
  (let ((dictate-live-pause 0.7) (dictate-live-min-speech 0.3)
        (dictate-live-max-phrase 25) (dictate-live-sensitivity 3.0)
        (dictate-live-min-level 150) (dictate-live-max-gap 5))
    (let ((phrases (dictate-test--feed
                    (append (dictate-test--frames 40 12)
                            (dictate-test--frames 3000 1)
                            (dictate-test--frames 40 1)))))
      (should (= (length phrases) 1))
      (should (< 6.8 (car phrases) 7.0)))))

(ert-deftest dictate-test-steady-sound-is-not-speech ()
  ;; A steady hum louder than the minimum (a fan) is not taken for speech.
  (let ((dictate-live-pause 0.7) (dictate-live-min-speech 0.3)
        (dictate-live-max-phrase 25) (dictate-live-sensitivity 3.0)
        (dictate-live-min-level 150))
    (should (null (dictate-test--feed (dictate-test--frames 1000 5))))))

(ert-deftest dictate-test-noisy-room ()
  ;; Background noise above the minimum level is learnt, so pauses
  ;; still end phrases.
  (let ((dictate-live-pause 0.7) (dictate-live-min-speech 0.3)
        (dictate-live-max-phrase 25) (dictate-live-sensitivity 3.0)
        (dictate-live-min-level 150))
    (should (= 2 (length (dictate-test--feed
                          (append (dictate-test--frames 400 1.0)
                                  (dictate-test--frames 4000 1.0)
                                  (dictate-test--frames 400 1.0)
                                  (dictate-test--frames 4000 1.0)
                                  (dictate-test--frames 400 1.0))))))))

(defun dictate-test--hiss (low high seconds)
  "Return SECONDS of frames whose levels jump between LOW and HIGH at random."
  (let ((frames nil))
    (dotimes (_ (round (* seconds 50)))
      (push (car (dictate-test--frames (+ low (random (- high low))) 0.02)) frames))
    frames))

(ert-deftest dictate-test-loud-hiss ()
  ;; A mic turned all the way up: hiss that jumps between 1000 and 4000.
  ;; Taking the quietest frame as the noise level made most of the hiss
  ;; count as speech, so phrases never ended.
  (let ((dictate-live-pause 0.7) (dictate-live-min-speech 0.3)
        (dictate-live-max-phrase 25) (dictate-live-sensitivity 3.0)
        (dictate-live-min-level 150))
    (let ((phrases (dictate-test--feed
                    (append (dictate-test--hiss 1000 4000 3)
                            (dictate-test--frames 14000 1.5)
                            (dictate-test--hiss 1000 4000 2)
                            (dictate-test--frames 14000 1.5)
                            (dictate-test--hiss 1000 4000 2)))))
      (should (= (length phrases) 2))
      ;; Nothing is dropped between the phrases; only the hiss after
      ;; the last pause is left over (3 + 1.5 + 2 + 1.5 + 0.7 s).
      (should (< 8.6 (apply #'+ phrases) 8.8)))))

(ert-deftest dictate-test-stop-without-pause-sends-recording ()
  ;; If nothing was ever taken for speech, stopping still sends the
  ;; recording for transcription instead of dropping it.
  (let ((dictate-live-min-speech 0.3) (dictate-live-max-phrase 25)
        (dictate-live-sensitivity 3.0) (dictate-live-min-level 20000)
        (sent nil)
        (session (dictate--session-create :live t)))
    (cl-letf (((symbol-function 'dictate--enqueue)
               (lambda (_s data &optional _gap) (push (/ (length data) 32000.0) sent)))
              ((symbol-function 'dictate--next) #'ignore))
      (dolist (f (dictate-test--frames 3000 2)) (dictate--frame session f))
      (dictate--recording-ended session))
    (should (equal sent '(2.0)))))

(ert-deftest dictate-test-long-phrase-is-cut ()
  (let ((dictate-live-pause 0.7) (dictate-live-min-speech 0.3)
        (dictate-live-max-phrase 5) (dictate-live-sensitivity 3.0)
        (dictate-live-min-level 150))
    ;; Words with short gaps between them, for 12 seconds, no pause.
    (let ((phrases (dictate-test--feed
                    (apply #'append
                           (make-list 46 (append (dictate-test--frames 3000 0.2)
                                                 (dictate-test--frames 40 0.06)))))))
      (should (= (length phrases) 3))
      (should (<= (apply #'max phrases) 5.1)))))

;;;; Recording end to end, with ffmpeg reading a file instead of a microphone

(defun dictate-test--wait (pred seconds)
  "Wait until PRED is true or SECONDS pass."
  (let ((end (+ (float-time) seconds)))
    (while (and (not (funcall pred)) (< (float-time) end))
      (accept-process-output nil 0.1))
    (funcall pred)))

(defun dictate-test--fake-nemo (dir text)
  "Write a fake nemo-speech in DIR that checks the WAV and prints TEXT.
TEXT may hold several phrases separated by |; call N prints the Nth.
Each call appends its arguments and the WAV length to DIR/calls."
  (let ((f (expand-file-name "nemo-speech" dir)))
    (with-temp-file f
      (insert "#!/bin/sh\n"
              "dir=" (shell-quote-argument dir) "\n"
              "args=\"$*\"\n"
              "[ \"$1\" = transcribe ] || exit 2\n"
              "wav=\"$2\"\n"
              "len=$(ffprobe -v error -show_entries format=duration -of csv=p=0 \"$wav\") || exit 3\n"
              "n=$(( $(cat \"$dir/count\" 2>/dev/null || echo 0) + 1 )); echo $n > \"$dir/count\"\n"
              "echo \"$len $args\" >> \"$dir/calls\"\n"
              "echo '[asr] model=orukeet head=tdt backend=Vulkan0' >&2\n"
              "sleep 0.3\n"
              "printf '%s\\n' " (shell-quote-argument text)
              " | cut -d'|' -f$n\n"))
    (set-file-modes f #o755)
    f))

(defun dictate-test--calls (dir)
  "Return the lines logged by the fake nemo-speech in DIR."
  (let ((f (expand-file-name "calls" dir)))
    (and (file-exists-p f)
         (split-string (with-temp-buffer (insert-file-contents f)
                                         (buffer-string))
                       "\n" t))))

(defmacro dictate-test--with-setup (text &rest body)
  "Run BODY with ffmpeg reading the test WAV and a fake nemo-speech printing TEXT."
  (declare (indent 1))
  `(let* ((dir (make-temp-file "dictate-e2e" t))
          (wav (or (getenv "DICTATE_TEST_WAV")
                   (let ((w (expand-file-name "tone.wav" dir)))
                     (call-process "ffmpeg" nil nil nil "-v" "error" "-f" "lavfi"
                                   "-i" "sine=frequency=440:duration=8" w)
                     w)))
          (dictate-input-args (list "-re" "-i" wav))
          (dictate-program (or (getenv "DICTATE_TEST_NEMO")
                               (dictate-test--fake-nemo dir ,text)))
          (dictate-model (or (getenv "DICTATE_TEST_MODEL")
                                      (let ((m (expand-file-name "test.gguf" dir)))
                                        (write-region "" nil m) m)))
          (dictate-keep-audio nil)
          (dictate-vocabulary nil)
          (dictate-extra-args nil)
          (dictate-live nil)
          (dictate--recording nil)
          (dictate--jobs 0)
          ;; Keep the user's corrections and recent phrases out of it.
          (dictate-corrections nil)
          (dictate-corrections-file (expand-file-name "corrections.eld" dir))
          (dictate--file-corrections nil)
          (dictate-text-functions nil)
          (dictate-recent-phrases 20)
          (dictate--phrases nil)
          (dictate--audio-directory nil))
     (unwind-protect (progn ,@body)
       (dictate--delete-audio)
       (delete-directory dir t))))

(ert-deftest dictate-test-record-stop-insert ()
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-setup "The kidney filters blood."
    (with-temp-buffer
      (insert "Notes: ")
      (dictate-toggle)
      (should dictate--recording)
      (let ((process (dictate--session-process dictate--recording)))
        (sleep-for 2)
        (dictate-toggle)                ; sends q to ffmpeg
        (should (dictate-test--wait (lambda () (not (process-live-p process))) 10))
        ;; It stopped because of q, not the kill timer.
        (should (= (process-exit-status process) 0)))
      (should (dictate-test--wait (lambda () (> (buffer-size) 8)) 60))
      (should (dictate-test--wait (lambda () (= dictate--jobs 0)) 10))
      (if (getenv "DICTATE_TEST_NEMO")
          (message "Real nemo-speech wrote: %S" (buffer-string))
        (should (equal (buffer-string) "Notes: The kidney filters blood."))))))

(ert-deftest dictate-test-live-phrases ()
  ;; Two tone bursts with a pause between them, like two phrases.
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-setup "The heart pumps.|Blood to the lungs."
    (let ((dictate-live t)
          (dictate-live-pause 0.7)
          (dictate-sentence-pause 1.5)
          (dictate-live-min-speech 0.3)
          (dictate-live-sensitivity 3.0)
          (dictate-live-min-level 150)
          (wav (expand-file-name "phrases.wav" dir)))
      (call-process "ffmpeg" nil nil nil "-v" "error" "-f" "lavfi" "-i"
                    "aevalsrc=0.15*sin(2*PI*440*t)*(between(t\\,1\\,2.5)+between(t\\,3.7\\,5.2))+0.002*random(0):s=16000:d=8"
                    wav)
      (setq dictate-input-args (list "-re" "-i" wav))
      (with-temp-buffer
        (insert "Notes: ")
        (dictate-toggle)
        (let ((process (dictate--session-process dictate--recording)))
          ;; The first phrase is typed while still recording.
          (should (dictate-test--wait
                   (lambda () (string-match-p "pumps" (buffer-string))) 6))
          (should (process-live-p process))
          (sleep-for 1.5)
          (dictate-toggle)
          (should (dictate-test--wait (lambda () (not (process-live-p process))) 10)))
        (should (dictate-test--wait
                 (lambda () (string-match-p "lungs" (buffer-string))) 10))
        (should (equal (buffer-string) "Notes: The heart pumps blood to the lungs."))
        (should (= (point) (point-max)))
        (should (= (length (dictate-test--calls dir)) 2))))))

(ert-deftest dictate-test-transcribe ()
  ;; A fake nemo-speech: its log on stderr, the text on stdout.
  (let* ((dir (make-temp-file "dictate-nemo" t))
         (exe (expand-file-name "nemo-speech" dir))
         (wav (expand-file-name "a.wav" dir))
         (dictate-program exe)
         (dictate-model (expand-file-name "orukeet.gguf" dir))
         (dictate-punctuation 'model)
         (dictate--jobs 0)
         (result 'none))
    (unwind-protect
        (progn
          (with-temp-file exe
            (insert "#!/bin/sh\n"
                    "[ \"$1\" = transcribe ] || exit 2\n"
                    "[ -f \"$2\" ] || exit 3\n"
                    "echo '[asr] model=orukeet head=tdt backend=Vulkan0' >&2\n"
                    "echo 'So I said hello to Dr. Müller.'\n"
                    "echo '[nemo-speech] transcribe session finished' >&2\n"))
          (set-file-modes exe #o755)
          (write-region "" nil wav)
          (dictate--transcribe wav (lambda (text) (setq result text)))
          (should (dictate-test--wait (lambda () (not (eq result 'none))) 10))
          (should (equal result "So I said hello to Dr. Müller."))
          ;; The audio is left for the caller, to keep for replay.
          (should (file-exists-p wav))
          ;; A failure gives nil.
          (with-temp-file exe (insert "#!/bin/sh\necho 'no GPU' >&2\nexit 1\n"))
          (write-region "" nil wav)
          (setq result 'none)
          (dictate--transcribe wav (lambda (text) (setq result text)))
          (should (dictate-test--wait (lambda () (not (eq result 'none))) 10))
          (should (null result))
          (should (= dictate--jobs 0)))
      (delete-directory dir t))))

;;;; The speech server

(defconst dictate-test--fake-server
  (expand-file-name "fake-server.py"
                    (file-name-directory (or load-file-name buffer-file-name)))
  "A stand-in for nemo-speech serve, run by python3.")

(defun dictate-test--fake-nemo-server (dir text)
  "Write a fake nemo-speech in DIR whose serve command runs a fake server.
Transcribe works as in `dictate-test--fake-nemo', printing TEXT; the
server answers with TEXT too, from DIR/server-text.  Each start of the
server appends its arguments to DIR/serve-args; it fails at once when
DIR/serve-fail exists, and waits DIR/serve-sleep seconds before it
listens when that exists."
  (let ((f (dictate-test--fake-nemo dir text)))
    (with-temp-buffer
      (insert-file-contents f)
      (goto-char (point-min))
      (forward-line 2)                  ; after #!/bin/sh and dir=
      (insert "if [ \"$1\" = serve ]; then\n"
              "  echo \"$*\" >> \"$dir/serve-args\"\n"
              "  [ -f \"$dir/serve-fail\" ] && exit 2\n"
              "  [ -f \"$dir/serve-sleep\" ] && sleep \"$(cat \"$dir/serve-sleep\")\"\n"
              "  exec python3 " (shell-quote-argument dictate-test--fake-server)
              " \"$dir\" \"$@\"\n"
              "fi\n")
      (write-region nil nil f nil 'silent))
    (let ((coding-system-for-write 'utf-8))
      (write-region text nil (expand-file-name "server-text" dir) nil 'silent))
    f))

(defun dictate-test--lines (dir name)
  "Return the lines of the file NAME in DIR, or nil when there is none."
  (let ((f (expand-file-name name dir)))
    (and (file-exists-p f)
         (split-string (with-temp-buffer
                         (let ((coding-system-for-read 'utf-8))
                           (insert-file-contents f))
                         (buffer-string))
                       "\n" t))))

(defmacro dictate-test--with-server (text &rest body)
  "Run BODY with a fake nemo-speech whose server and transcribe print TEXT.
DIR is its folder.  Skipped without python3 and curl."
  (declare (indent 1))
  `(progn
     (skip-unless (and (executable-find "python3") (executable-find "curl")))
     (let* ((dir (make-temp-file "dictate-server" t))
            (dictate-program (dictate-test--fake-nemo-server dir ,text))
            (dictate-model (let ((m (expand-file-name "test.gguf" dir)))
                             (write-region "" nil m) m))
            (dictate-device nil)
            (dictate-extra-args nil)
            (dictate-server t)
            (dictate-server-port (+ 20000 (random 10000)))
            (dictate-server-idle-minutes nil)
            (dictate-language "en")
            (dictate-punctuation 'model)
            (dictate-vocabulary nil)
            (dictate-vocabulary-from-corrections nil)
            (dictate-corrections nil)
            (dictate--server nil)
            (dictate--server-failure nil)
            (dictate--server-idle-timer nil)
            (dictate--jobs 0)
            (dictate--audio-directory nil))
       (unwind-protect (progn ,@body)
         (dictate-server-stop)
         (dictate--delete-audio)
         (delete-directory dir t)))))

(ert-deftest dictate-test-server-starts-and-stops ()
  (dictate-test--with-server "Hello."
    (dictate--server-ensure)
    (should (eq (dictate--server-state) 'starting))
    (should (dictate-test--wait #'dictate--server-ready-p 10))
    (should (eq (dictate--server-state) 'ready))
    (let ((args (car (dictate-test--lines dir "serve-args")))
          (file (dictate--server-file dictate--server))
          (process (dictate--server-process dictate--server)))
      (should (string-match-p "--host 127\\.0\\.0\\.1" args))
      (should (string-match-p (format "--port %d" dictate-server-port) args))
      (should (string-match-p "--no-ui" args))
      ;; The key is in a file only you can read, never on a command line.
      (should-not (string-match-p (regexp-quote (dictate--server-key)) args))
      (should (= (file-modes file) #o600))
      (should (string-match-p (regexp-quote (dictate--server-key))
                              (with-temp-buffer (insert-file-contents file)
                                                (buffer-string))))
      (dictate-server-stop)
      (should (dictate-test--wait (lambda () (not (process-live-p process))) 5))
      (should (eq (dictate--server-state) 'off))
      (should-not (file-exists-p file)))))

(ert-deftest dictate-test-server-disabled ()
  (dictate-test--with-server "Hello."
    (let ((dictate-server nil))
      (dictate--server-ensure)
      (should-not dictate--server)
      (should (eq (dictate--server-state) 'disabled)))))

(ert-deftest dictate-test-server-restart-on-change ()
  (dictate-test--with-server "Hello."
    (dictate--server-ensure)
    (should (dictate-test--wait #'dictate--server-ready-p 10))
    (let ((dictate-model (expand-file-name "other.gguf" dir)))
      (write-region "" nil dictate-model)
      ;; The running server has the old model: not used any more.
      (should-not (dictate--server-ready-p))
      (dictate--server-ensure)
      (should (dictate-test--wait #'dictate--server-ready-p 10))
      (let ((starts (dictate-test--lines dir "serve-args")))
        (should (= (length starts) 2))
        (should (string-match-p "other\\.gguf" (cadr starts)))))))

(ert-deftest dictate-test-server-start-failure ()
  (dictate-test--with-server "Hello."
    (let ((fail (expand-file-name "serve-fail" dir)))
      (write-region "" nil fail)
      (dictate--server-ensure)
      (should (dictate-test--wait (lambda () (eq (dictate--server-state) 'failed)) 5))
      ;; Not tried again with every phrase...
      (dictate--server-ensure)
      (sleep-for 0.5)
      (should (= (length (dictate-test--lines dir "serve-args")) 1))
      ;; ...but again the next time you dictate.
      (delete-file fail)
      (dictate--server-reset-failure)
      (dictate--server-ensure)
      (should (dictate-test--wait #'dictate--server-ready-p 10)))))

(ert-deftest dictate-test-server-idle-stop ()
  (dictate-test--with-server "Hello."
    (let ((dictate-server-idle-minutes 0.02)) ; 1.2 seconds
      (dictate--server-ensure)
      (should (dictate-test--wait #'dictate--server-ready-p 10))
      (should (dictate-test--wait (lambda () (eq (dictate--server-state) 'off)) 5)))))

(defun dictate-test--server-ready ()
  "Start the speech server and wait until it answers."
  (dictate--server-ensure)
  (should (dictate-test--wait #'dictate--server-ready-p 10)))

(defun dictate-test--wav (dir)
  "Write half a second of silence as a WAV file in DIR and return its name."
  (let ((wav (expand-file-name "phrase.wav" dir)))
    (dictate--write-wav (make-string 16000 0) wav)
    wav))

(defun dictate-test--transcribe-now (wav)
  "Transcribe WAV with `dictate--transcribe' and return the text."
  (let ((result 'none))
    (dictate--transcribe wav (lambda (text) (setq result text)))
    (should (dictate-test--wait (lambda () (not (eq result 'none))) 10))
    result))

(defun dictate-test--last-request (dir)
  "Return the form fields of the last request the fake server in DIR got."
  (json-read-from-string (car (last (dictate-test--lines dir "requests")))))

(ert-deftest dictate-test-server-transcribe ()
  (dictate-test--with-server "So I said hello to Dr. Müller."
    (dictate-test--server-ready)
    (let ((wav (dictate-test--wav dir)))
      (should (equal (dictate-test--transcribe-now wav)
                     "So I said hello to Dr. Müller."))
      ;; The audio is left for the caller, to keep for replay.
      (should (file-exists-p wav))
      (should-not (dictate-test--lines dir "calls"))
      (should (= (length (dictate-test--lines dir "requests")) 1))
      (should (= dictate--jobs 0)))))

(ert-deftest dictate-test-server-request-fields ()
  (dictate-test--with-server "Hello."
    (dictate-test--server-ready)
    (let* ((wav (dictate-test--wav dir))
           (commands nil)
           (spy (lambda (&rest args) (push (plist-get args :command) commands))))
      (let ((dictate-language "hu")
            (dictate-punctuation 'spoken)
            (dictate-vocabulary '("Dr. O'Brien" "@home" "a, b")))
        (advice-add 'make-process :before spy)
        (unwind-protect (dictate-test--transcribe-now wav)
          (advice-remove 'make-process spy)))
      (let ((request (dictate-test--last-request dir)))
        (should (equal (alist-get 'language request) "hu"))
        (should (equal (alist-get 'automatic_punctuation request) "false"))
        (should (equal (alist-get 'response_format request) "text"))
        (should (string-prefix-p "@" (alist-get 'file request)))
        ;; Sent as written: quotes, commas and @ do not upset anything.
        (should (equal (json-read-from-string (alist-get 'speech_contexts request))
                       [((phrases . ["Dr. O'Brien" "@home" "a, b"]))])))
      ;; The key is never on a command line.
      (should commands)
      (dolist (command commands)
        (dolist (arg command)
          (should-not (string-match-p (regexp-quote (dictate--server-key)) arg))))
      ;; Without a language, vocabulary or `spoken', none of them is sent.
      (let ((dictate-language nil))
        (dictate-test--transcribe-now wav))
      (let ((request (dictate-test--last-request dir)))
        (should-not (assq 'language request))
        (should-not (assq 'automatic_punctuation request))
        (should-not (assq 'speech_contexts request))))))

(ert-deftest dictate-test-server-foreign-port ()
  ;; Something answers on the port, but turns the phrase down (another
  ;; program, or a server that lost its key): the phrase is not lost.
  (skip-unless (executable-find "ffprobe"))
  (dictate-test--with-server "From the program.|Again from the program."
    (write-region "401" nil (expand-file-name "server-status" dir))
    (dictate-test--server-ready)
    (let ((wav (dictate-test--wav dir)))
      (should (equal (dictate-test--transcribe-now wav) "From the program."))
      (should (eq (dictate--server-state) 'failed))
      ;; The next phrase does not try the server again.
      (should (equal (dictate-test--transcribe-now wav) "Again from the program."))
      (should (= (length (dictate-test--lines dir "requests")) 1))
      (should (= (length (dictate-test--lines dir "calls")) 2))
      (should (= dictate--jobs 0)))))

(ert-deftest dictate-test-server-dies ()
  ;; The server goes away while it transcribes a phrase.
  (skip-unless (executable-find "ffprobe"))
  (dictate-test--with-server "From the program."
    (write-region "1" nil (expand-file-name "server-delay" dir))
    (dictate-test--server-ready)
    (let ((wav (dictate-test--wav dir))
          (result 'none))
      (dictate--transcribe wav (lambda (text) (setq result text)))
      (should (dictate-test--wait (lambda () (dictate-test--lines dir "requests")) 5))
      (delete-process (dictate--server-process dictate--server))
      (should (dictate-test--wait (lambda () (not (eq result 'none))) 10))
      (should (equal result "From the program."))
      (should (eq (dictate--server-state) 'failed))
      (should (= dictate--jobs 0)))))

(ert-deftest dictate-test-server-cancel ()
  ;; Cancelling while the server transcribes: nothing typed, audio gone.
  (dictate-test--with-server "Hello."
    (write-region "1" nil (expand-file-name "server-delay" dir))
    (dictate-test--server-ready)
    (with-temp-buffer
      (let* ((wav (dictate-test--wav dir))
             (session (dictate--session-create
                       :marker (copy-marker (point)) :live t
                       :queue (list (list :wav wav :gap nil :language "en")))))
        (dictate--next session)
        (should (dictate-test--wait (lambda () (dictate-test--lines dir "requests")) 5))
        (setf (dictate--session-cancelled session) t)
        (should (dictate-test--wait (lambda () (= dictate--jobs 0)) 10))
        (should (dictate-test--wait (lambda () (not (dictate--session-busy session))) 2))
        (should (equal (buffer-string) ""))
        (should-not (file-exists-p wav))))))

(ert-deftest dictate-test-server-not-ready-uses-program ()
  ;; While the server starts, phrases are transcribed as before.
  (skip-unless (executable-find "ffprobe"))
  (dictate-test--with-server "From the program."
    (write-region "From the server." nil (expand-file-name "server-text" dir))
    (write-region "1.5" nil (expand-file-name "serve-sleep" dir))
    (let ((wav (dictate-test--wav dir)))
      (should (equal (dictate-test--transcribe-now wav) "From the program."))
      ;; It asked the server to start, for the next phrases.
      (should (dictate-test--wait #'dictate--server-ready-p 10))
      (should (equal (dictate-test--transcribe-now wav) "From the server.")))))

(ert-deftest dictate-test-server-fallback-keeps-language ()
  ;; A phrase dictated in Hungarian is transcribed in Hungarian when the
  ;; server fails, even though the language was set only while it was sent.
  (skip-unless (executable-find "ffprobe"))
  (dictate-test--with-server "Szia."
    (write-region "401" nil (expand-file-name "server-status" dir))
    (dictate-test--server-ready)
    (let ((wav (dictate-test--wav dir))
          (result 'none))
      (let ((dictate-language "hu"))
        (dictate--transcribe wav (lambda (text) (setq result text))))
      (should (dictate-test--wait (lambda () (not (eq result 'none))) 10))
      (should (string-match-p "--language hu" (car (dictate-test--lines dir "calls")))))))

(ert-deftest dictate-test-server-stop-while-sending ()
  ;; Stopping the server while it transcribes a phrase is not a failure:
  ;; the phrase is still typed, and the server starts again next time.
  (skip-unless (executable-find "ffprobe"))
  (dictate-test--with-server "From the program."
    (write-region "1" nil (expand-file-name "server-delay" dir))
    (dictate-test--server-ready)
    (let ((wav (dictate-test--wav dir))
          (result 'none))
      (dictate--transcribe wav (lambda (text) (setq result text)))
      (should (dictate-test--wait (lambda () (dictate-test--lines dir "requests")) 5))
      (dictate-server-stop)
      (should (dictate-test--wait (lambda () (not (eq result 'none))) 10))
      (should (equal result "From the program."))
      (should-not dictate--server-failure)
      (should (eq (dictate--server-state) 'off)))))

(ert-deftest dictate-test-server-port-in-use ()
  ;; Something else listens on the port: dictate does not start a server
  ;; there, nor send it anything.
  (dictate-test--with-server "Hello."
    (let* ((config (expand-file-name "other.yaml" dir))
           (other (progn
                    (write-region "http:\n  api-key: other\n" nil config)
                    (make-process
                     :name "dictate-test-other" :noquery t
                     :command (list "python3" dictate-test--fake-server dir "serve"
                                    "--port" (number-to-string dictate-server-port)
                                    "--config" config)))))
      (unwind-protect
          (progn
            (should (dictate-test--wait
                     (lambda () (zerop (call-process "curl" nil nil nil "-s" "-o" null-device
                                                     (dictate--server-url "/health"))))
                     5))
            (dictate--server-ensure)
            (should (eq (dictate--server-state) 'failed))
            (should (string-match-p "in use" dictate--server-failure))
            (should-not (dictate-test--lines dir "serve-args")))
        (delete-process other)))))

(ert-deftest dictate-test-check-server ()
  (let ((check (lambda ()
                 (dictate-check)
                 (with-current-buffer "*dictate-check*" (buffer-string)))))
    (dictate-test--with-server "Hello."
      (let ((dictate-server nil))
        (should (string-match-p "^OK speech server: off (dictate-server is nil)"
                                (funcall check))))
      (should (string-match-p "^OK speech server: starts when you dictate"
                              (funcall check)))
      (dictate-test--server-ready)
      (should (string-match-p (format "^OK speech server: running on 127\\.0\\.0\\.1:%d"
                                      dictate-server-port)
                              (funcall check)))
      (dictate--server-fail "it stopped")
      (should (string-match-p "^-- speech server: it stopped; phrases are transcribed one run at a time"
                              (funcall check))))))

(ert-deftest dictate-test-transcript-file ()
  (should (equal (dictate--transcript-file "/v/talk.mkv" "text") "/v/talk.txt"))
  (should (equal (dictate--transcript-file "/v/talk.mkv" "srt") "/v/talk.srt"))
  (should (equal (dictate--transcript-file "/v/a.b.webm" "vtt") "/v/a.b.vtt")))

(ert-deftest dictate-test-correct-transcript ()
  (let* ((dir (make-temp-file "dictate-srt" t))
         (srt (expand-file-name "t.srt" dir))
         (dictate-corrections '(("smart b one" . "SMARCB1") ("um" . "")))
         (dictate-filler-words nil)     ; corrections alone
         (dictate-corrections-file (expand-file-name "none.eld" dir))
         (dictate--file-corrections nil))
    (unwind-protect
        (progn
          (with-temp-file srt
            (insert "1\n00:00:01,000 --> 00:00:03,000\n"
                    "Um, the protein for smart B one\nis lost.\n\n"
                    "2\n00:00:03,000 --> 00:00:04,500\nOkay.\n"))
          (dictate--correct-transcript srt)
          (should (equal (with-temp-buffer (insert-file-contents srt) (buffer-string))
                         (concat "1\n00:00:01,000 --> 00:00:03,000\n"
                                 ", the protein for SMARCB1\nis lost.\n\n"
                                 "2\n00:00:03,000 --> 00:00:04,500\nOkay.\n"))))
      (delete-directory dir t))))

(ert-deftest dictate-test-transcribe-file ()
  (skip-unless (executable-find "ffmpeg"))
  (let* ((dir (make-temp-file "dictate-file" t))
         (exe (expand-file-name "nemo-speech" dir))
         (video (expand-file-name "talk.mkv" dir))
         (dictate-program exe)
         (dictate-model (expand-file-name "orukeet.gguf" dir))
         (dictate-language "en")
         (dictate-punctuation 'spoken)
         (dictate-device nil)
         (dictate-vocabulary nil)
         (dictate-extra-args nil)
         (dictate-file-format "srt")
         (dictate-corrections '(("troponine" . "troponin")))
         (dictate-corrections-file (expand-file-name "none.eld" dir))
         (dictate--file-corrections nil)
         (dictate--jobs 0)
         (srt (expand-file-name "talk.srt" dir)))
    (unwind-protect
        (progn
          ;; It writes the transcript where --output says, and logs its arguments.
          (with-temp-file exe
            (insert "#!/bin/sh\n"
                    "echo \"$*\" > " (shell-quote-argument (expand-file-name "args" dir)) "\n"
                    "[ \"$1\" = transcribe ] || exit 2\n"
                    "ffprobe -v error -show_entries stream=sample_rate,channels"
                    " -of csv=p=0 \"$2\" > " (shell-quote-argument (expand-file-name "probe" dir))
                    " || exit 3\n"
                    "while [ \"$1\" != --output ]; do shift; done\n"
                    "printf '1\\n00:00:00,000 --> 00:00:02,000\\nThe troponine is up.\\n' > \"$2\"\n"))
          (set-file-modes exe #o755)
          (write-region "" nil dictate-model)
          (call-process "ffmpeg" nil nil nil "-v" "error" "-f" "lavfi" "-i"
                        "sine=frequency=440:duration=2" "-f" "lavfi" "-i"
                        "color=c=black:s=64x64:d=2" "-ac" "2" "-ar" "44100" video)
          (dictate-transcribe-file video)
          (should (= dictate--jobs 1))
          (should (dictate-test--wait (lambda () (= dictate--jobs 0)) 20))
          (should (equal (with-temp-buffer (insert-file-contents srt) (buffer-string))
                         "1\n00:00:00,000 --> 00:00:02,000\nThe troponin is up.\n"))
          ;; The model punctuates a whole recording; the WAV is 16 kHz mono.
          (let ((args (with-temp-buffer
                        (insert-file-contents (expand-file-name "args" dir))
                        (buffer-string))))
            (should-not (string-match-p "--no-punctuation" args))
            (should (string-match-p (concat "--format srt --output " (regexp-quote srt)) args)))
          (should (equal (string-trim (with-temp-buffer
                                        (insert-file-contents (expand-file-name "probe" dir))
                                        (buffer-string)))
                         "16000,1"))
          (should-not (directory-files temporary-file-directory nil "\\`dictate-file-.*\\.wav\\'"))
          (when-let ((buffer (find-buffer-visiting srt))) (kill-buffer buffer))
          ;; A file ffmpeg cannot read is reported, and the count goes back.
          (write-region "not a video" nil video)
          (dictate-transcribe-file video)
          (should (dictate-test--wait (lambda () (= dictate--jobs 0)) 20))
          (should-error (dictate-transcribe-file video "pdf") :type 'user-error))
      (when-let ((buffer (find-buffer-visiting srt))) (kill-buffer buffer))
      (delete-directory dir t))))

(ert-deftest dictate-test-meeting ()
  ;; Two files stand for the speakers and the microphone.  What is said
  ;; is typed as it is: "new line" and "stop dictating" are not commands.
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-setup "We start with the new line of drugs.|Then stop dictating notes."
    (let* ((dictate-live nil)           ; a meeting is live all the same
           (dictate-live-pause 0.7)
           (dictate-sentence-pause 1.5)
           (dictate-live-min-speech 0.3)
           (dictate-live-sensitivity 3.0)
           (dictate-live-min-level 150)
           (dictate-meeting-speakers nil)
           (them (expand-file-name "them.wav" dir))
           (me (expand-file-name "me.wav" dir))
           (dictate-meeting-input-args
            (list "-re" "-i" them "-re" "-i" me "-filter_complex"
                  "amix=inputs=2:duration=longest:normalize=0,highpass=f=100")))
      (call-process "ffmpeg" nil nil nil "-v" "error" "-f" "lavfi" "-i"
                    "aevalsrc=0.15*sin(2*PI*440*t)*between(t\\,1\\,2.5)+0.002*random(0):s=16000:d=12"
                    them)
      (call-process "ffmpeg" nil nil nil "-v" "error" "-f" "lavfi" "-i"
                    "aevalsrc=0.15*sin(2*PI*330*t)*between(t\\,3.7\\,5.2)+0.002*random(0):s=16000:d=12"
                    me)
      (with-temp-buffer
        (dictate-meeting)
        (should (dictate--session-meeting dictate--recording))
        (should (string-match-p "Meeting" (dictate--mode-line-string)))
        (let ((process (dictate--session-process dictate--recording)))
          (should (dictate-test--wait
                   (lambda () (string-match-p "drugs" (buffer-string))) 6))
          (should (dictate-test--wait
                   (lambda () (string-match-p "notes" (buffer-string))) 8))
          (should dictate--recording)  ; "stop dictating" did not stop it
          (dictate-meeting)
          (should (dictate-test--wait (lambda () (not (process-live-p process))) 10)))
        (should (equal (buffer-string)
                       "We start with the new line of drugs then stop dictating notes."))
        ;; The microphone's own filter is not added to the meeting's.
        (should-not (member "-af" (process-command
                                   (dictate--session-process dictate--last-session))))))))

(ert-deftest dictate-test-meeting-speakers ()
  ;; After the meeting the whole recording is transcribed again with who
  ;; speaks, and replaces the live text; text changed meanwhile is kept.
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-setup "unused"
    (let* ((dictate-live-pause 0.7)
           (dictate-sentence-pause 1.5)
           (dictate-live-min-speech 0.3)
           (dictate-live-sensitivity 3.0)
           (dictate-live-min-level 150)
           (dictate-meeting-speakers t)
           (dictate-corrections '(("pulmonery" . "pulmonary")))
           (talk (expand-file-name "talk.wav" dir))
           (dictate-meeting-input-args (list "-re" "-i" talk)))
      ;; A phrase is typed live; the --diarize pass writes two speakers,
      ;; with its arguments logged.
      (with-temp-file dictate-program
        (insert "#!/bin/sh\n"
                "case \"$*\" in *--diarize*)\n"
                "  echo \"$*\" > " (shell-quote-argument (expand-file-name "diarize" dir)) "\n"
                "  ffprobe -v error -show_entries format=duration -of csv=p=0 \"$2\" >> "
                (shell-quote-argument (expand-file-name "diarize" dir)) " || exit 3\n"
                "  while [ \"$1\" != --output ]; do shift; done\n"
                "  printf 'Speaker 1: Is it pulmonery?\\n\\nSpeaker 2: Yes.\\n' > \"$2\" ;;\n"
                "*) echo 'Is it pulmonary? Yes.' ;;\n"
                "esac\n"))
      (call-process "ffmpeg" nil nil nil "-v" "error" "-f" "lavfi" "-i"
                    "aevalsrc=0.15*sin(2*PI*440*t)*between(t\\,1\\,2.5)+0.002*random(0):s=16000:d=4"
                    talk)
      (dolist (edit '(nil t))
        (with-temp-buffer
          (insert "Notes:")
          (dictate-meeting)
          (should (dictate-test--wait
                   (lambda () (string-match-p "Yes" (buffer-string))) 8))
          (when edit                    ; inside the meeting's text
            (goto-char (point-min)) (search-forward "Is") (replace-match "Was"))
          (should (dictate-test--wait (lambda () (null dictate--recording)) 10))
          (should (dictate-test--wait
                   (lambda () (string-match-p "Speaker 2" (buffer-string))) 20))
          (should (dictate-test--wait (lambda () (= dictate--jobs 0)) 10))
          (should (equal (buffer-string)
                         (if edit
                             (concat "Notes: Was it pulmonary? Yes.\n\n"
                                     "Speaker 1: Is it pulmonary?\n\nSpeaker 2: Yes.")
                           (concat "Notes: Speaker 1: Is it pulmonary?\n\n"
                                   "Speaker 2: Yes."))))
          ;; The whole meeting, all 4 seconds, went to the --diarize pass.
          (let ((log (with-temp-buffer
                       (insert-file-contents (expand-file-name "diarize" dir))
                       (buffer-string))))
            (should (string-match-p "--format text" log))
            (should (string-match "\n\\([0-9.]+\\)" log))
            (should (> (string-to-number (match-string 1 log)) 3.5)))
          ;; The meeting's audio is gone.
          (should-not (directory-files (dictate--audio-directory) nil "\\`meeting-")))))))

(ert-deftest dictate-test-cancel ()
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-setup "Should not appear."
    (with-temp-buffer
      (dictate-toggle)
      (let ((process (dictate--session-process dictate--recording)))
        (sleep-for 1)
        (dictate-cancel)
        (should (dictate-test--wait (lambda () (not (process-live-p process))) 10))
        (accept-process-output nil 0.5)
        (should (null dictate--recording))
        (should (= dictate--jobs 0))
        (should (equal (buffer-string) ""))))))

(ert-deftest dictate-test-ffmpeg-error ()
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-setup "x"
    (let ((dictate-input-args '("-f" "lavfi" "-i" "nosuchfilter")))
      (with-temp-buffer
        (dictate-toggle)
        (let ((process (dictate--session-process dictate--recording)))
          (should (dictate-test--wait (lambda () (not (process-live-p process))) 10))
          (accept-process-output nil 0.2)
          (should (null dictate--recording))
          (should (= dictate--jobs 0)))))))

;;;; Corrections, replay, transcribing again, languages

(ert-deftest dictate-test-vocabulary-from-corrections ()
  (let ((dictate-vocabulary '("Takotsubo" "troponin"))
        (dictate-corrections '(("troponine" . "troponin") ("kama" . ",")
                               ("um" . "") ("e c g" . "ECG")))
        (dictate--file-corrections nil))
    (should (equal (dictate--vocabulary) '("Takotsubo" "troponin" "ECG")))
    (let ((dictate-vocabulary-from-corrections nil))
      (should (equal (dictate--vocabulary) '("Takotsubo" "troponin"))))))

(ert-deftest dictate-test-words ()
  (should (equal (dictate--words "Takotsubo's apixaban, ECG 5 mg x") '("Takotsubo's" "apixaban" "ECG" "mg")))
  (should (equal (dictate--words ", ") nil)))

(ert-deftest dictate-test-dictionary-word-list ()
  (let* ((dir (make-temp-file "dictate-dict" t))
         (dictate-dictionary (expand-file-name "enchant/en_CA.dic" dir))
         (dictate-corrections nil)
         (dictate-corrections-file (expand-file-name "corrections.eld" dir))
         (dictate--file-corrections nil))
    (unwind-protect
        (with-temp-buffer
          (dictate-correct "a pick a band" "apixaban")
          (dictate-correct "taco tsubo" "Takotsubo apixaban")
          (dictate-correct "kama" ",")
          (with-temp-buffer
            (insert-file-contents dictate-dictionary)
            (should (equal (buffer-string) "apixaban\nTakotsubo\n"))))
      (delete-directory dir t))))

(ert-deftest dictate-test-dictionary-ispell ()
  ;; Only words the spell checker does not know are added.
  (skip-unless (executable-find "aspell"))
  (require 'ispell)
  (let* ((dir (make-temp-file "dictate-ispell" t))
         (pdict (expand-file-name "pws" dir))
         (ispell-program-name "aspell")
         (ispell-personal-dictionary pdict)
         (ispell-local-dictionary nil)
         (ispell-dictionary "en"))
    (unwind-protect
        (progn
          (should (equal (dictate--add-to-ispell '("Takotsubo" "pharmacy" "apixaban"))
                         '("Takotsubo" "apixaban")))
          ;; aspell saves the dictionary in its own time.
          (dictate-test--wait (lambda () (file-exists-p pdict)) 5)
          (with-temp-buffer
            (insert-file-contents pdict)
            (should (string-match-p "^Takotsubo$" (buffer-string)))
            (should (string-match-p "^apixaban$" (buffer-string)))
            (should-not (string-match-p "pharmacy" (buffer-string)))))
      (ispell-kill-ispell t)
      (delete-directory dir t))))

(ert-deftest dictate-test-feedback ()
  (let ((heard nil))
    (let ((dictate-command-feedback (lambda (result) (push result heard)))
          (dictate-commands (append '(("look up" ignore rest)
                                      ("fail" (lambda (_) (error "No")) rest))
                                    dictate-commands)))
      (with-temp-buffer
        (let ((session (dictate-test--session 1 :live t)))
          (dictate--insert "Look up troponin." session)
          (dictate--insert "Fail now." session)
          (dictate--insert "Voice mark." session)
          (dictate--insert "New line." session))))
    ;; New line is seen where you type, so it makes no sound.
    (should (equal heard '(done failed done))))
  ;; A tone is ffplay's, with the play arguments.
  (let ((dictate-command-feedback 'tone)
        (dictate-play-program "ffplay")
        (command nil))
    (cl-letf (((symbol-function 'executable-find) (lambda (p) (concat "/usr/bin/" p)))
              ((symbol-function 'make-process)
               (lambda (&rest args) (setq command (plist-get args :command)))))
      (dictate--feedback 'failed)
      (should (equal command (append '("/usr/bin/ffplay") dictate-play-args
                                     '("-f" "lavfi" "sine=frequency=220:duration=0.25")))))))

(ert-deftest dictate-test-corrections ()
  (let ((dictate-corrections '(("troponine" . "troponin")
                               ("e c g" . "ECG")
                               ("tug a" . "toggle")
                               ("um" . "")))
        (dictate-corrections-file "/nonexistent/corrections.eld")
        (dictate--file-corrections nil))
    ;; Whole words only, in any case; the capital follows what was heard,
    ;; unless the correction has capitals of its own.
    (should (equal (dictate--apply-corrections "Troponine and troponine, not troponines.")
                   "Troponin and troponin, not troponines."))
    (should (equal (dictate--apply-corrections "Order an E C G and an e-c-g.")
                   "Order an ECG and an ECG."))
    (should (equal (dictate--apply-corrections "Tug a the mode.") "Toggle the mode."))
    ;; An acronym's capitals are not a sentence's.
    (let ((dictate-corrections '(("ECG" . "electrocardiogram"))))
      (should (equal (dictate--apply-corrections "An ECG. Ecg first.")
                     "An electrocardiogram. Electrocardiogram first.")))
    ;; A correction to nothing drops the word and its space.
    (should (equal (dictate--apply-corrections "The um patient, um, is fine.")
                   "The patient, , is fine."))
    (should (equal (dictate--apply-corrections "Umbrella.") "Umbrella."))))

(ert-deftest dictate-test-text-functions ()
  (let ((dictate-corrections '(("troponine" . "troponin")))
        (dictate-corrections-file "/nonexistent/corrections.eld")
        (dictate--file-corrections nil)
        (dictate-text-functions
         (list (lambda (text) (concat text "!"))
               (lambda (text) (unless (string-prefix-p "Ignore" text) text)))))
    ;; Corrections come first, then the functions in order.
    (should (equal (dictate--process-text "A troponine.") "A troponin.!"))
    ;; A function returning nil drops the phrase.
    (should (null (dictate--process-text "Ignore this.")))
    (should (null (dictate--process-text nil)))
    ;; Nothing heard stays nothing: the functions are not called.
    (should (equal (dictate--process-text "") ""))))

(ert-deftest dictate-test-correct-command ()
  (let* ((dir (make-temp-file "dictate-corr" t))
         (dictate-corrections nil)
         (dictate-corrections-file (expand-file-name "sub/corrections.eld" dir))
         (dictate--file-corrections nil))
    (unwind-protect
        (with-temp-buffer
          (insert "Start a Troponine drip.")
          (goto-char 12)                ; inside "Troponine"
          (dictate-correct "troponine" "heparin")
          ;; Fixed here, with the capital it had.
          (should (equal (buffer-string) "Start a Heparin drip."))
          (should (file-exists-p dictate-corrections-file))
          (should (equal (dictate--learned-corrections) '(("troponine" . "heparin"))))
          ;; Correcting the same word again replaces the old correction.
          (goto-char (point-max))
          (dictate-correct "Troponine" "troponin")
          (should (equal (buffer-string) "Start a Heparin drip."))
          (should (equal (dictate--learned-corrections) '(("Troponine" . "troponin"))))
          ;; And applies to what is dictated from now on.
          (should (equal (dictate--process-text "check troponine levels")
                         "check troponin levels"))
          ;; A region works too, and an empty correction drops it.
          (erase-buffer)
          (insert "The um patient is fine.")
          (set-mark 5) (goto-char 7) (activate-mark)
          (let ((transient-mark-mode t))
            (dictate-correct "um" ""))
          (should (equal (buffer-string) "The patient is fine.")))
      (delete-directory dir t))))

(ert-deftest dictate-test-recent-phrases ()
  (let* ((dictate-recent-phrases 2)
         (dictate--phrases nil)
         (dictate--audio-directory nil)
         (wavs (cl-loop repeat 3 collect (make-temp-file "dt" nil ".wav"))))
    (unwind-protect
        (with-temp-buffer
          (insert "One. Two. Three.")
          (cl-loop for wav in wavs
                   for (s . e) in '((1 . 5) (6 . 10) (11 . 17))
                   do (dictate--remember wav "en" (copy-marker s) (copy-marker e)))
          ;; Only the last two are kept, in a private folder.
          (should (= (length dictate--phrases) 2))
          (should-not (file-exists-p (car wavs)))
          (should (= (logand (file-modes dictate--audio-directory) #o077) 0))
          (let ((kept (mapcar (lambda (p) (plist-get p :wav)) dictate--phrases)))
            (should (seq-every-p #'file-exists-p kept))
            (should (equal (mapcar #'file-name-directory kept)
                           (make-list 2 (file-name-as-directory dictate--audio-directory)))))
          ;; The phrase at point, or else the last one.
          (goto-char 8)
          (should (= (plist-get (dictate--phrase) :start) 6))
          (goto-char 2)
          (should (= (plist-get (dictate--phrase) :start) 11))
          ;; Deleting the audio, as when Emacs exits.
          (let ((folder dictate--audio-directory))
            (dictate--delete-audio)
            (should-not (file-exists-p folder))
            (should-error (dictate--phrase-audio (dictate--phrase)) :type 'user-error)))
      (dictate--delete-audio)))
  ;; With none kept, the audio is deleted at once.
  (let ((dictate-recent-phrases 0)
        (dictate--phrases nil)
        (wav (make-temp-file "dt" nil ".wav")))
    (dictate--remember wav "en" nil nil)
    (should-not (file-exists-p wav))
    (should (null dictate--phrases))
    (should-error (dictate--phrase) :type 'user-error)))

(ert-deftest dictate-test-switch-language ()
  (let ((dictate-language "en")
        (dictate-languages '("en" "fr"))
        (global-mode-string nil))
    (dictate-switch-language)
    (should (equal dictate-language "fr"))
    (dictate-switch-language)
    (should (equal dictate-language "en"))
    (dictate-switch-language "auto")
    (should (null dictate-language))
    ;; From "detect", the cycle starts again.
    (dictate-switch-language)
    (should (equal dictate-language "en"))
    (dictate-switch-language "de")
    (should (equal dictate-language "de"))
    (dictate-switch-language)
    (should (equal dictate-language "en"))
    ;; The mode line shows it while dictating.
    (let ((dictate--recording (dictate--session-create :live t)))
      (should (string-match-p "\\[en\\]" (dictate--mode-line-string)))
      (let ((dictate-languages '("en")))
        (should-not (string-match-p "\\[" (dictate--mode-line-string)))))))

(ert-deftest dictate-test-replay-and-retranscribe ()
  ;; Dictate two phrases, the second in French, then replay the one at
  ;; point and transcribe it again with a correction learnt meanwhile.
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-setup "The heart pumps.|Blood to the lunges.|Blood to the lunges."
    (let ((dictate-live t)
          (dictate-live-pause 0.7)
          (dictate-sentence-pause 1.5)
          (dictate-live-min-speech 0.3)
          (dictate-live-sensitivity 3.0)
          (dictate-live-min-level 150)
          (dictate-language "en")
          (dictate-languages '("en" "fr"))
          (played (expand-file-name "played" dir))
          (player (expand-file-name "player" dir))
          (wav (expand-file-name "phrases.wav" dir)))
      (call-process "ffmpeg" nil nil nil "-v" "error" "-f" "lavfi" "-i"
                    "aevalsrc=0.15*sin(2*PI*440*t)*(between(t\\,1\\,2.5)+between(t\\,3.7\\,5.2))+0.002*random(0):s=16000:d=7"
                    wav)
      (with-temp-file player
        (insert "#!/bin/sh\nfor a; do f=\"$a\"; done\n"
                "ffprobe -v error -show_entries format=duration -of csv=p=0 \"$f\" > "
                (shell-quote-argument played) "\n"))
      (set-file-modes player #o755)
      (setq dictate-input-args (list "-re" "-i" wav))
      (with-temp-buffer
        (insert "Notes: ")
        (dictate-toggle)
        ;; Switch to French once the first phrase is typed.
        (should (dictate-test--wait
                 (lambda () (string-match-p "pumps" (buffer-string))) 6))
        (dictate-switch-language)
        (let ((process (dictate--session-process dictate--recording)))
          (should (dictate-test--wait (lambda () (not (process-live-p process))) 10)))
        (should (dictate-test--wait
                 (lambda () (string-match-p "lunges" (buffer-string))) 10))
        (should (dictate-test--wait (lambda () (= dictate--jobs 0)) 10))
        (should (equal (buffer-string) "Notes: The heart pumps blood to the lunges."))
        ;; Each phrase was transcribed in the language it was said in.
        (let ((calls (dictate-test--calls dir)))
          (should (string-match-p "--language en" (nth 0 calls)))
          (should (string-match-p "--language fr" (nth 1 calls))))
        (should (= (length dictate--phrases) 2))
        ;; Replay the phrase at point.
        (goto-char 35)                  ; in "lunges"
        (let ((dictate-play-program player) (dictate-play-args nil))
          (dictate-replay)
          (should (dictate-test--wait (lambda () (file-exists-p played)) 5)))
        (should (< 1.5 (string-to-number
                        (with-temp-buffer (insert-file-contents played) (buffer-string)))
                   7))
        ;; Learn a correction, then transcribe the phrase again.
        (let ((dictate-corrections '(("lunges" . "lungs"))))
          (dictate-retranscribe)
          (should (dictate-test--wait
                   (lambda () (string-match-p "lungs\\." (buffer-string))) 10)))
        (should (equal (buffer-string) "Notes: The heart pumps blood to the lungs."))
        (should (string-match-p "--language fr" (nth 2 (dictate-test--calls dir))))
        ;; The phrase's text is the new text, for the next replay or retry.
        (let ((phrase (dictate--phrase-at 35)))
          (should (equal (buffer-substring (plist-get phrase :start) (plist-get phrase :end))
                         " blood to the lungs.")))))))

;;;; Typing in other programs

(defvar dictate-test--engine nil
  "The fake IBus engine: a plist with :serial, :before, :focused and :typed.
:typed lists each (BACKSPACES TEXT) it was sent, newest first.")

(defun dictate-test--engine-call (method &rest args)
  "Answer METHOD with ARGS as dictate's IBus engine would."
  (pcase method
    ("Context" (list (plist-get dictate-test--engine :serial)
                     (plist-get dictate-test--engine :before)))
    ("Type" (when (plist-get dictate-test--engine :focused)
              (push (list (nth 1 args) (nth 2 args))
                    (plist-get dictate-test--engine :typed))
              t))))

(defmacro dictate-test--with-desktop (&rest body)
  "Run BODY with `session' typing into a fake program in front."
  (declare (indent 0))
  `(let ((dictate-test--engine (list :serial 1 :before "" :focused t :typed nil))
         (dictate-recent-phrases 0)
         (kill-ring nil))
     (cl-letf (((symbol-function 'dictate--desktop-call) #'dictate-test--engine-call))
       (with-current-buffer (get-buffer-create dictate--desktop-buffer)
         (erase-buffer)
         (let ((session (dictate-test--session (point) :live t :desktop "")))
           (unwind-protect (progn ,@body)
             (kill-buffer dictate--desktop-buffer)))))))

(defun dictate-test--typed ()
  "Return what the fake engine was sent, oldest first."
  (reverse (plist-get dictate-test--engine :typed)))

(ert-deftest dictate-test-desktop-call-timeout ()
  "A call to the engine gives up soon, so a stuck engine cannot freeze Emacs."
  (require 'dbus)
  (let (called)
    (cl-letf (((symbol-function 'dbus-call-method)
               (lambda (&rest args) (setq called args) nil)))
      (dictate--desktop-call "Type" :uint32 2 "hi"))
    (should (equal (memq :timeout called)
                   (list :timeout dictate--desktop-timeout :uint32 2 "hi")))
    (should (<= dictate--desktop-timeout 5000))))

(ert-deftest dictate-test-desktop-type ()
  (dictate-test--with-desktop
    (dictate--type-phrase "The patient is stable." session '(:gap 2))
    ;; A short pause: the full stop is taken back with a backspace.
    (dictate--type-phrase "And walking." session '(:gap 0.5))
    (should (equal (dictate-test--typed)
                   '((0 "The patient is stable.") (1 " and walking."))))
    ;; "new line" is typed as a new line, and "delete that" with backspaces.
    (dictate--type-phrase "New line." session '(:gap 2))
    (dictate--type-phrase "Seen today." session '(:gap 2))
    (dictate--type-phrase "Delete that." session '(:gap 2))
    (should (equal (nthcdr 2 (dictate-test--typed))
                   '((0 "\n") (0 "Seen today.") (11 ""))))))

(ert-deftest dictate-test-desktop-typed-meanwhile ()
  (dictate-test--with-desktop
    (dictate--type-phrase "The patient is stable." session '(:gap 2))
    ;; You typed or went to another window: nothing typed before is taken
    ;; back, and the phrase is fitted to the text before the cursor.
    (setq dictate-test--engine (plist-put dictate-test--engine :serial 2))
    (setq dictate-test--engine (plist-put dictate-test--engine :before "Dear Dr Lewis,\nThanks for"))
    (dictate--type-phrase "Seeing her." session '(:gap 0.5))
    (dictate--type-phrase "Delete that." session '(:gap 2))
    (dictate--type-phrase "Delete that." session '(:gap 2))
    (should (equal (dictate-test--typed)
                   '((0 "The patient is stable.") (0 " seeing her.") (12 ""))))))

(ert-deftest dictate-test-desktop-no-program ()
  (dictate-test--with-desktop
    (setq dictate-test--engine (plist-put dictate-test--engine :focused nil))
    (dictate--type-phrase "Call the pharmacy." session '(:gap 2))
    (should (equal (current-kill 0 t) "Call the pharmacy."))
    ;; Once a window has the focus again, typing starts afresh there.
    (setq dictate-test--engine (plist-put dictate-test--engine :focused t))
    (dictate--type-phrase "Then the lab." session '(:gap 0.5))
    (should (equal (dictate-test--typed) '((0 "Then the lab."))))))

(ert-deftest dictate-test-desktop-mode-line ()
  (dictate-test--with-desktop
    (let ((dictate--recording session))
      (should (string-match-p "→ desktop" (dictate--mode-line-string))))))

;;;; Corrections switch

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

(ert-deftest dictate-test-transcribe-file-corrections-off ()
  "With corrections off, a file transcript is left as it was heard."
  (let ((dictate-use-corrections nil)
        (dictate-filler-words '("um"))
        (dictate-corrections '(("troponine" . "troponin")))
        (file (make-temp-file "dictate-test" nil ".srt"
                              "1\n00:00:00,000 --> 00:00:02,000\nUm, the troponine is up.\n")))
    (unwind-protect
        (progn
          (dictate--correct-transcript file)
          (should (equal (with-temp-buffer (insert-file-contents file) (buffer-string))
                         "1\n00:00:00,000 --> 00:00:02,000\nUm, the troponine is up.\n")))
      (delete-file file))))

(ert-deftest dictate-test-correct-says-corrections-off ()
  "A correction is still learnt while corrections are off, and says so."
  (let* ((dir (make-temp-file "dictate-test" t))
         (dictate-corrections-file (expand-file-name "c.eld" dir))
         (dictate--file-corrections nil)
         (dictate-use-corrections nil)
         said)
    (unwind-protect
        (cl-letf (((symbol-function 'message)
                   (lambda (fmt &rest args) (setq said (apply #'format fmt args)))))
          (with-temp-buffer
            (dictate-correct "troponine" "troponin"))
          (should (equal (dictate--learned-corrections) '(("troponine" . "troponin"))))
          (should (string-suffix-p "; corrections are off" said)))
      (delete-directory dir t))))

;;;; Languages for files and meetings

(defmacro dictate-test--with-file-nemo (&rest body)
  "Run BODY with `dir', a fake nemo-speech that logs its arguments to
DIR/args, and `video', a two-second file to transcribe."
  (declare (indent 0))
  `(let* ((dir (make-temp-file "dictate-file" t))
          (dictate-program (expand-file-name "nemo-speech" dir))
          (dictate-model (expand-file-name "orukeet.gguf" dir))
          (dictate-file-format "text")
          (dictate-vocabulary nil)
          (dictate-extra-args nil)
          (dictate--jobs 0)
          (video (expand-file-name "talk.wav" dir)))
     (unwind-protect
         (progn
           (with-temp-file dictate-program
             (insert "#!/bin/sh\n"
                     "echo \"$*\" > " (shell-quote-argument (expand-file-name "args" dir)) "\n"
                     "while [ \"$1\" != --output ]; do shift; done\n"
                     "echo 'Jó napot.' > \"$2\"\n"))
           (set-file-modes dictate-program #o755)
           (write-region "" nil dictate-model)
           (call-process "ffmpeg" nil nil nil "-v" "error" "-f" "lavfi" "-i"
                         "sine=d=2" video)
           ,@body)
       (dolist (b (buffer-list))
         (when (and (buffer-file-name b) (string-prefix-p dir (buffer-file-name b)))
           (kill-buffer b)))
       (delete-directory dir t))))

(defun dictate-test--file-args (dir)
  "The arguments the fake nemo-speech in DIR was last called with."
  (with-temp-buffer (insert-file-contents (expand-file-name "args" dir))
                    (buffer-string)))

(ert-deftest dictate-test-transcribe-file-language ()
  "A file can be transcribed in another language, leaving yours alone."
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-file-nemo
    (let ((dictate-language "en"))
      (dictate-transcribe-file video "text" nil "hu")
      (should (dictate-test--wait (lambda () (= dictate--jobs 0)) 20))
      (should (string-match-p "--language hu" (dictate-test--file-args dir)))
      (should (equal dictate-language "en")))))

(ert-deftest dictate-test-transcribe-file-asks-language ()
  "With several languages, you are asked which one the file is in."
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-file-nemo
    (let ((dictate-language "en")
          (dictate-languages '("en" "hu")))
      (cl-letf (((symbol-function 'read-file-name) (lambda (&rest _) video))
                ((symbol-function 'completing-read) (lambda (&rest _) "hu")))
        (call-interactively #'dictate-transcribe-file))
      (should (dictate-test--wait (lambda () (= dictate--jobs 0)) 20))
      (should (string-match-p "--language hu" (dictate-test--file-args dir)))
      (delete-file (expand-file-name "talk.txt" dir))
      (let ((dictate-languages '("en")))
        (cl-letf (((symbol-function 'read-file-name) (lambda (&rest _) video))
                  ((symbol-function 'completing-read)
                   (lambda (&rest _) (error "Asked for a language"))))
          (call-interactively #'dictate-transcribe-file))
        (should (dictate-test--wait (lambda () (= dictate--jobs 0)) 20))
        (should (string-match-p "--language en" (dictate-test--file-args dir))))
      ;; "auto" lets the model tell.
      (delete-file (expand-file-name "talk.txt" dir))
      (dictate-transcribe-file video "text" nil "auto")
      (should (dictate-test--wait (lambda () (= dictate--jobs 0)) 20))
      (should-not (string-match-p "--language" (dictate-test--file-args dir))))))

(ert-deftest dictate-test-diarize-arguments ()
  (let ((dictate-diarization-model nil))
    (should (equal (dictate--diarize-arguments) '("--diarize"))))
  (let ((dictate-diarization-model "m.gguf"))
    (should (equal (dictate--diarize-arguments) '("--diarize" "--diar-model" "m.gguf")))))

(ert-deftest dictate-test-meeting-speakers-language ()
  "Speakers are labelled in the language the meeting started in."
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-setup "unused"
    (let* ((dictate-live-pause 0.7)
           (dictate-meeting-speakers t)
           (dictate-language "hu")
           (talk (expand-file-name "talk.wav" dir))
           (dictate-meeting-input-args (list "-re" "-i" talk)))
      (with-temp-file dictate-program
        (insert "#!/bin/sh\n"
                "case \"$*\" in *--diarize*)\n"
                "  echo \"$*\" > " (shell-quote-argument (expand-file-name "diarize" dir)) "\n"
                "  while [ \"$1\" != --output ]; do shift; done\n"
                "  printf 'Speaker 1: Igen.\\n' > \"$2\" ;;\n"
                "*) echo 'Igen.' ;;\n"
                "esac\n"))
      (call-process "ffmpeg" nil nil nil "-v" "error" "-f" "lavfi" "-i"
                    "aevalsrc=0.15*sin(2*PI*440*t)*between(t\\,1\\,2.5)+0.002*random(0):s=16000:d=4"
                    talk)
      (with-temp-buffer
        (dictate-meeting)
        (setq dictate-language "en")
        (should (dictate-test--wait (lambda () (null dictate--recording)) 10))
        (should (dictate-test--wait (lambda () (= dictate--jobs 0)) 20))
        (should (string-match-p "--language hu"
                                (with-temp-buffer
                                  (insert-file-contents (expand-file-name "diarize" dir))
                                  (buffer-string))))))))

;;;; Timed words

(defun dictate-test--w (word start end &optional speaker)
  "A timed word."
  (append (list :word word :start start :end end)
          (and speaker (list :speaker speaker))))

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

;;;; Timed words for other packages

(defmacro dictate-test--with-words (&rest body)
  "Run BODY with `dir', `wav' (two seconds), and a fake nemo-speech.
It logs its arguments to DIR/args; exits 1 when DIR/FAIL exists, or
when DIR/DIARIZE_FAILS exists and it is asked for speakers; otherwise
writes two words after -o, the second \"troponine.\"."
  (declare (indent 0))
  `(let* ((dir (make-temp-file "dictate-words" t))
          (dictate-program (expand-file-name "nemo-speech" dir))
          (dictate-model (expand-file-name "orukeet.gguf" dir))
          (dictate-language "en")
          (dictate-use-corrections t)
          (dictate-vocabulary nil)
          (dictate-vocabulary-from-corrections nil)
          (dictate-corrections nil)
          (dictate-filler-words nil)
          (dictate-extra-args nil)
          (dictate-device nil)
          (dictate-diarization-model nil)
          (dictate--jobs 0)
          (wav (expand-file-name "talk.wav" dir)))
     (unwind-protect
         (progn
           (with-temp-file dictate-program
             (insert "#!/bin/sh\n"
                     "cd " (shell-quote-argument dir) "\n"
                     "echo \"$*\" > args\n"
                     "[ -e FAIL ] && exit 1\n"
                     "case \"$*\" in *--diarize*) [ -e DIARIZE_FAILS ] && exit 1 ;; esac\n"
                     "while [ \"$1\" != -o ]; do shift; done\n"
                     "echo '{\"words\": [{\"word\": \"Jó\", \"start\": 0, \"end\": 0.3, "
                     "\"confidence\": 1, \"speaker\": 1}, {\"word\": \"troponine.\", "
                     "\"start\": 0.4, \"end\": 0.9, \"confidence\": 1, \"speaker\": 2}], "
                     "\"duration\": 1.0}' > \"$2\"\n"))
           (set-file-modes dictate-program #o755)
           (write-region "" nil dictate-model)
           (call-process "ffmpeg" nil nil nil "-v" "error" "-f" "lavfi" "-i"
                         "sine=d=2" wav)
           ,@body)
       (delete-directory dir t))))

(defun dictate-test--words (file &rest options)
  "Call `dictate-transcribe-words' on FILE with OPTIONS; return its result."
  (let (result (calls 0))
    (apply #'dictate-transcribe-words file
           (lambda (r) (setq result r calls (1+ calls)))
           options)
    (should (dictate-test--wait (lambda () result) 20))
    (accept-process-output nil 0.2)
    (should (= calls 1))
    result))

(defun dictate-test--args (dir)
  (with-temp-buffer (insert-file-contents (expand-file-name "args" dir))
                    (buffer-string)))

(ert-deftest dictate-test-timed-words ()
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-words
    (let ((result (dictate-test--words wav :speakers t :corrections nil :language "hu")))
      (should (equal (plist-get result :words)
                     (list (dictate-test--w "Jó" 0 0.3 1)
                           (dictate-test--w "troponine." 0.4 0.9 2))))
      (should (equal (plist-get result :duration) 1.0))
      (let ((args (dictate-test--args dir)))
        (should (string-match-p "--word-times" args))
        (should (string-match-p "--diarize" args))
        (should (string-match-p "--language hu" args))
        (should-not (string-match-p "--speech-context" args))))))

(ert-deftest dictate-test-timed-words-corrections ()
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-words
    (let* ((dictate-corrections '(("troponine" . "troponin")))
           (dictate-vocabulary '("x"))
           (result (dictate-test--words wav :corrections t)))
      (should (equal (plist-get (cadr (plist-get result :words)) :word) "troponin."))
      (should-not (plist-get (car (plist-get result :words)) :speaker))
      (should (string-match-p "--speech-context x" (dictate-test--args dir))))))

(ert-deftest dictate-test-timed-words-auto-language ()
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-words
    (dictate-test--words wav :language 'auto)
    (should-not (string-match-p "--language" (dictate-test--args dir)))))

(ert-deftest dictate-test-timed-words-captures-settings ()
  "Settings changed while it runs don't change the call."
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-words
    (let ((dictate-corrections '(("troponine" . "troponin")))
          (dictate-language "hu")
          result)
      (dictate-transcribe-words wav (lambda (r) (setq result r)))
      (setq dictate-use-corrections nil dictate-language "en")
      (should (dictate-test--wait (lambda () result) 20))
      (should (equal (plist-get (cadr (plist-get result :words)) :word) "troponin."))
      (should (string-match-p "--language hu" (dictate-test--args dir))))))

(ert-deftest dictate-test-timed-words-speakers-fail ()
  "When speakers can't be told apart, the words still come."
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-words
    (write-region "" nil (expand-file-name "DIARIZE_FAILS" dir))
    (let ((result (dictate-test--words wav :speakers t)))
      (should (= (length (plist-get result :words)) 2))
      (should-not (plist-get (car (plist-get result :words)) :speaker))
      (should (stringp (plist-get result :speakers-error))))))

(ert-deftest dictate-test-timed-words-failure-cleans-up ()
  "A failure is reported once, and leaves no audio behind."
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-words
    (let ((before (directory-files (dictate--audio-directory))))
      (write-region "" nil (expand-file-name "FAIL" dir))
      (should (stringp (plist-get (dictate-test--words wav) :error)))
      (should (equal (directory-files (dictate--audio-directory)) before))
      (let ((bad (expand-file-name "x.wav" dir)))
        (write-region "not audio" nil bad)
        (should (stringp (plist-get (dictate-test--words bad) :error))))
      (should (equal (directory-files (dictate--audio-directory)) before)))))

(ert-deftest dictate-test-timed-words-missing-file ()
  (should-error (dictate-transcribe-words "/nonexistent.wav" #'ignore) :type 'user-error))

(defmacro dictate-test--with-diarizer (&rest body)
  "Run BODY with `dir', `wav' and a fake nemo-speech that diarizes.
It logs its arguments to DIR/args, exits 1 when DIR/FAIL exists, and
otherwise writes two overlapping turns after -o, later one first."
  (declare (indent 0))
  `(let* ((dir (make-temp-file "dictate-speakers" t))
          (dictate-program (expand-file-name "nemo-speech" dir))
          (dictate-diarization-model nil)
          (dictate--jobs 0)
          (wav (expand-file-name "talk.wav" dir)))
     (unwind-protect
         (progn
           (with-temp-file dictate-program
             (insert "#!/bin/sh\n"
                     "cd " (shell-quote-argument dir) "\n"
                     "echo \"$*\" > args\n"
                     "[ -e FAIL ] && exit 1\n"
                     ;; Like nemo-speech: an existing output needs --force.
                     "case \"$*\" in *--force*) force=1 ;; esac\n"
                     "while [ \"$1\" != -o ]; do shift; done\n"
                     "[ -e \"$2\" ] && [ -z \"$force\" ] && exit 1\n"
                     "echo '{\"file\": \"x\", \"segments\": ["
                     "{\"start\": 7.141, \"end\": 12.589, \"speaker\": 2}, "
                     "{\"start\": 0.0, \"end\": 7.359, \"speaker\": 1}]}' > \"$2\"\n"))
           (set-file-modes dictate-program #o755)
           (call-process "ffmpeg" nil nil nil "-v" "error" "-f" "lavfi" "-i"
                         "sine=d=2" wav)
           ,@body)
       (delete-directory dir t))))

(defun dictate-test--speakers (file)
  "Call `dictate-speakers' on FILE; return its result."
  (let (result (calls 0))
    (dictate-speakers file (lambda (r) (setq result r calls (1+ calls))))
    (should (dictate-test--wait (lambda () result) 20))
    (accept-process-output nil 0.2)
    (should (= calls 1))
    result))

(ert-deftest dictate-test-speakers ()
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-diarizer
    (should (equal (plist-get (dictate-test--speakers wav) :turns)
                   '((:start 0.0 :end 7.359 :speaker 1)
                     (:start 7.141 :end 12.589 :speaker 2))))
    (let ((args (dictate-test--args dir)))
      (should (string-prefix-p "diarize " args))
      (should (string-match-p "--format json" args))
      (should-not (string-match-p "--model" args)))
    (let ((dictate-diarization-model "m.gguf"))
      (dictate-test--speakers wav)
      (should (string-match-p "--model m.gguf" (dictate-test--args dir))))))

(ert-deftest dictate-test-speakers-failure ()
  "A failure is reported once, and leaves no audio behind."
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-diarizer
    (let ((before (directory-files (dictate--audio-directory))))
      (write-region "" nil (expand-file-name "FAIL" dir))
      (should (stringp (plist-get (dictate-test--speakers wav) :error)))
      (should (equal (directory-files (dictate--audio-directory)) before)))))

;;;; Recording and short phrases for other packages

(defun dictate-test--duration (file)
  "FILE's length in seconds, by ffprobe."
  (string-to-number
   (with-temp-buffer
     (call-process "ffprobe" nil t nil "-v" "error" "-show_entries"
                   "format=duration" "-of" "csv=p=0" file)
     (buffer-string))))

(defun dictate-test--phrase (file &rest options)
  "Call `dictate-transcribe-phrase' on FILE with OPTIONS; return its result."
  (let (result (calls 0))
    (apply #'dictate-transcribe-phrase file
           (lambda (r) (setq result r calls (1+ calls)))
           options)
    (should (dictate-test--wait (lambda () result) 20))
    (accept-process-output nil 0.2)
    (should (= calls 1))
    result))

(ert-deftest dictate-test-record ()
  "A recording goes to a WAV only you can read, in the private folder."
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-setup "x"
    (let ((recording (dictate-record)))
      (should (process-live-p recording))
      (sleep-for 1)
      (let ((file (dictate-record-stop recording)))
        (should-not (process-live-p recording))
        (should (file-exists-p file))
        (should (file-in-directory-p file (dictate--audio-directory)))
        (should (= (file-modes file) #o600))
        (should (< 0.5 (dictate-test--duration file) 2))
        (delete-file file)))))

(ert-deftest dictate-test-record-max-seconds ()
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-setup "x"
    (let ((recording (dictate-record 0.5)))
      (should (dictate-test--wait (lambda () (not (process-live-p recording))) 5))
      (let ((file (dictate-record-stop recording)))
        (should (< (dictate-test--duration file) 0.7))
        (delete-file file)))))

(ert-deftest dictate-test-record-fails ()
  "When ffmpeg can't record, stopping gives nil and leaves no file."
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-setup "x"
    (let* ((dictate-input-args '("-i" "/nonexistent/no.wav"))
           (before (directory-files (dictate--audio-directory)))
           (recording (dictate-record)))
      (should (dictate-test--wait (lambda () (not (process-live-p recording))) 5))
      (should-not (dictate-record-stop recording))
      (should (equal (directory-files (dictate--audio-directory)) before)))))

(ert-deftest dictate-test-record-starts-server ()
  "Recording loads the model, so the phrase is quick to transcribe."
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-server "Hello."
    (let* ((dictate-input-args '("-f" "lavfi" "-i" "anullsrc=r=16000:cl=mono"))
           (recording (dictate-record)))
      (should (memq (dictate--server-state) '(starting ready)))
      (ignore-errors (delete-file (dictate-record-stop recording))))))

(ert-deftest dictate-test-phrase-server ()
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-server "Jó napot."
    (dictate-test--server-ready)
    (let ((wav (dictate-test--wav dir)))
      (should (equal (dictate-test--phrase wav :language "hu" :corrections nil)
                     '(:text "Jó napot.")))
      (should (equal (alist-get 'language (dictate-test--last-request dir)) "hu"))
      ;; Your file is left alone.
      (should (file-exists-p wav)))))

(ert-deftest dictate-test-phrase-alone ()
  "Without the server, nemo-speech runs for the phrase; any audio is read."
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-setup "Um, troponine."
    (let* ((dictate-server nil)
           (dictate-corrections '(("troponine" . "troponin")))
           (mp3 (expand-file-name "p.mp3" dir))
           (before (directory-files (dictate--audio-directory))))
      (call-process "ffmpeg" nil nil nil "-v" "error" "-f" "lavfi" "-i"
                    "sine=d=1" mp3)
      (should (equal (dictate-test--phrase mp3 :corrections t) '(:text "Troponin.")))
      ;; The copy it made to read is gone.
      (should (equal (directory-files (dictate--audio-directory)) before)))))

(ert-deftest dictate-test-phrase-as-heard ()
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-setup "Um, troponine."
    (let ((dictate-server nil)
          (dictate-corrections '(("troponine" . "troponin")))
          (dictate-vocabulary '("x")))
      (should (equal (dictate-test--phrase wav :corrections nil)
                     '(:text "Um, troponine.")))
      (should-not (string-match-p "--speech-context"
                                  (car (dictate-test--calls dir)))))))

(ert-deftest dictate-test-phrase-captures-settings ()
  "Settings changed while it runs don't change the call."
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-setup "Jó napot."
    (let ((dictate-server nil) (dictate-language "en") result)
      (dictate-transcribe-phrase wav (lambda (r) (setq result r)) :language "hu")
      (setq dictate-language "fr")
      (should (dictate-test--wait (lambda () result) 20))
      (should (string-match-p "--language hu" (car (dictate-test--calls dir)))))))

(ert-deftest dictate-test-phrase-fails ()
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-setup "x"
    (let ((dictate-server nil)
          (dictate-program (expand-file-name "false" dir)))
      (with-temp-file dictate-program (insert "#!/bin/sh\nexit 1\n"))
      (set-file-modes dictate-program #o755)
      (should (stringp (plist-get (dictate-test--phrase wav) :error))))
    (should-error (dictate-transcribe-phrase "/nonexistent.wav" #'ignore)
                  :type 'user-error)))

(ert-deftest dictate-test-server-fallback-keeps-settings ()
  "A phrase the server fails on goes to nemo-speech with the same settings."
  (dictate-test--with-server "Hello."
    (dictate-test--server-ready)
    (let ((wav (dictate-test--wav dir)) (dictate-vocabulary '("x")) result)
      (let ((dictate-use-corrections nil))
        (dictate-server-stop)
        ;; Ready, as far as it knows, but gone.
        (setq dictate--server (dictate--server-create
                               :process (start-process "sleeper" nil "sleep" "30")
                               :config (dictate--server-wanted) :ready t))
        (dictate--transcribe wav (lambda (text) (setq result text))))
      (should (dictate-test--wait (lambda () result) 10))
      (should-not (string-match-p "--speech-context"
                                  (car (last (dictate-test--calls dir))))))))

;;;; Fixes from the review

(ert-deftest dictate-test-missing-ffmpeg-counts-no-job ()
  "Without ffmpeg, nothing is left behind and no job stays counted."
  (dictate-test--with-words
    (let ((dictate-ffmpeg-program "/nonexistent/ffmpeg")
          (before (directory-files (dictate--audio-directory))))
      (should-error (dictate-transcribe-words wav #'ignore))
      (should-error (dictate-speakers wav #'ignore))
      (should-error (dictate-transcribe-file wav "text"))
      (should (= dictate--jobs 0))
      (should (equal (directory-files (dictate--audio-directory)) before)))))

(defun dictate-test--clean (&rest texts)
  "The words of TEXTS after `dictate--clean-words', as one string."
  (let ((time 0) words)
    (dolist (text texts)
      (push (dictate-test--w text time (+ time 0.5)) words)
      (setq time (+ time 0.5)))
    (mapconcat (lambda (w) (plist-get w :word))
               (dictate--clean-words (nreverse words)) " ")))

(ert-deftest dictate-test-clean-words-filler-keeps-full-stop ()
  "A filler that ends a sentence leaves its full stop behind."
  (let ((dictate-corrections nil) (dictate-filler-words '("uh")))
    (should (equal (dictate-test--clean "The" "pain" "is" "sharp," "uh." "Then" "it")
                   "The pain is sharp. Then it"))))

(ert-deftest dictate-test-clean-words-filler-commas ()
  "A filler goes with the commas around it, as in dictation."
  (let ((dictate-corrections nil) (dictate-filler-words '("uh")))
    (should (equal (dictate-test--clean "The" "pain" "is," "uh," "sharp.")
                   "The pain is sharp."))))

(ert-deftest dictate-test-clean-words-empty-correction ()
  "A correction of nothing is skipped, not looped on."
  (let ((dictate-corrections '(("" . "x") ("  " . "y"))) (dictate-filler-words nil))
    (should (equal (dictate-test--clean "a" "b") "a b"))))

;;;; The small things from the review

(ert-deftest dictate-test-clean-words-many-matches ()
  "Thousands of corrections in an hour of words don't freeze Emacs."
  (let* ((dictate-corrections '(("troponine" . "troponin")))
         (dictate-filler-words nil)
         (words (let (list)
                  (dotimes (i 10000)
                    (push (dictate-test--w (if (zerop (% i 2)) "troponine" "up")
                                           i (+ i 0.5))
                          list))
                  (nreverse list)))
         (start (float-time))
         (out (dictate--clean-words words)))
    (should (< (- (float-time) start) 1.0))
    (should (= (length out) 10000))
    (should (equal (plist-get (car out) :word) "troponin"))
    (should (equal (plist-get (nth 9998 out) :word) "troponin"))
    (should (= (plist-get (nth 9998 out) :start) 9998))))

(ert-deftest dictate-test-clean-words-filler-rules-as-dictating ()
  "Fillers in timed words follow the rules of dictation."
  (let ((dictate-corrections nil) (dictate-filler-words '("um" "mm")))
    (should (equal (dictate-test--clean "I" "said" "UM" "loudly.") "I said UM loudly."))
    (should (equal (dictate-test--clean "It" "is" "5" "mm" "wide.") "It is 5 mm wide."))
    (should (equal (dictate-test--clean "Yes." "Um," "the" "end.") "Yes. The end."))
    (should (equal (dictate-test--clean "the" "Um" "end") "the Um end"))
    (should (equal (dictate-test--clean "um-hum" "yes") "um-hum yes"))))

(ert-deftest dictate-test-timed-words-diarization-model-at-call ()
  "The diarization model is the one set when you called."
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-words
    (let ((dictate-diarization-model "first.gguf") result)
      (dictate-transcribe-words wav (lambda (r) (setq result r)) :speakers t)
      (setq dictate-diarization-model "second.gguf")
      (should (dictate-test--wait (lambda () result) 20))
      (should (string-match-p "--diar-model first.gguf" (dictate-test--args dir))))))

(ert-deftest dictate-test-transcribe-file-corrections-at-call ()
  "Turning corrections off while a file runs doesn't change it."
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-file-nemo
    (let ((dictate-use-corrections t)
          (dictate-filler-words nil)
          (dictate-corrections '(("napot" . "estét"))))
      (dictate-transcribe-file video "text")
      (setq dictate-use-corrections nil)
      (should (dictate-test--wait (lambda () (= dictate--jobs 0)) 20))
      (should (equal (with-temp-buffer
                       (insert-file-contents (expand-file-name "talk.txt" dir))
                       (buffer-string))
                     "Jó estét.\n")))))

(ert-deftest dictate-test-transcribe-file-auto-symbol ()
  "The symbol `auto' lets the model tell, as \"auto\" does."
  (skip-unless (executable-find "ffmpeg"))
  (dictate-test--with-file-nemo
    (let ((dictate-language "en"))
      (dictate-transcribe-file video "text" nil 'auto)
      (should (dictate-test--wait (lambda () (= dictate--jobs 0)) 20))
      (should-not (string-match-p "--language" (dictate-test--file-args dir))))))

(provide 'dictate-test)
;;; dictate-test.el ends here
