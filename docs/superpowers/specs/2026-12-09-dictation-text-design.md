# Filler words, more punctuation, undo per phrase, headings and items

## Why

Ideas taken from earwig (github.com/thndrbrrr/earwig) that make dictated
notes cleaner with less fixing afterwards.

## Goals

1. **Filler words.**  `dictate-filler-words`, default
   `("um" "uh" "er" "erm" "hmm" "mm")`, removed as whole words, any case,
   with the commas around them ("So, um, the patient" → "So the
   patient"; "The pain is, uh, sharp" → "The pain is sharp"); at a
   sentence start the next word takes the capital ("Um, the patient" →
   "The patient"), as earwig does.  Before corrections run.  nil turns
   it off.
   Meetings and file transcripts get the same treatment.
2. **Spoken punctuation**, in `dictate-commands`, working anywhere in a
   phrase (WHERE `t`): "open paren" `(`, "close paren" `)`, "open quote"
   `"`, "close quote" `"`, "em dash" `—`, "ellipsis" and "dot dot dot" `…`.
   Spacing: an opening mark gets a space before it and none after; a
   closing mark, an em dash and an ellipsis attach to the word before;
   the text after a closing mark gets a space.  "chest pain open paren
   see above close paren today" → "chest pain (see above) today".
3. **Undo per phrase.**  Each phrase dictate types, with everything it
   does to fit it in (joining, spacing, a command's text), is one undo
   step: one `C-/` takes back one phrase.  Your own typing between
   phrases stays separate.
4. **Headings and list items** in Org and Markdown (`org-mode`,
   `markdown-mode` and modes derived from them); elsewhere the words are
   typed as text.
   - "new heading TEXT": a heading at the level of the heading you are
     under (level 1 when none); "new subheading TEXT": one deeper.
     TEXT is the rest of the phrase, without its final full stop; the
     next phrase goes on the line below.  Said alone, the next phrase
     is the heading's text.
   - "new item TEXT", "new checkbox TEXT": a new line `- TEXT` or
     `- [ ] TEXT`; the next phrase goes on after TEXT, on the same line.
   - Said in the middle of a phrase they work too: what comes before is
     typed first.

5. **"literal" escape.**  `dictate-literal-word`, default "literal"
   (nil turns it off).  Said right before a command's words, the command
   is not run and its words are typed, without "literal": "last
   menstrual literal period" → "last menstrual period"; "a literal new
   line" → "a new line".  This works for every kind of command (whole
   phrase, anywhere, end of phrase, `rest`, headings and items).
   "literal" before words that are not a command is typed as it is ("a
   literal translation").  Corrections run first, so a misheard
   "literal" can be corrected to it.

## Non-goals

"dash" alone (the DASH diet), "new sentence" (same as "period" with this
model), curly quotes, numbered lists, headings in other modes.

## Anti-goals

Undo steps that swallow your own typing.  A heading or item command that
fires inside ordinary dictation ("a new item on the menu") — accepted
risk for "new item" mid-phrase only in Org/Markdown; mitigated by
corrections and `dictate-commands` being editable.

## Approaches

- Fillers: a text function vs. corrections to "" — an option is plainer
  and survives the corrections file being edited.  **Option.**
- Punctuation spacing: special-case marks in `dictate--run-command`
  (chosen) vs. a new WHERE kind — the command format stays as it is.
- Undo: per phrase (chosen by the user) vs. whole dictation, which would
  fold in your own typing.
- Headings: new command kind that types at the dictation point and takes
  the rest of the phrase (chosen) vs. reusing `rest` commands, which run
  in the selected window, not where dictation types.

## Left to the builder

How the heading level is found (Org's and Markdown's own functions where
they exist), exact undo boundary placement, test structure.  Docs:
docstrings, header, README tables, manual, `make info`.
