# Keep the model loaded: transcribe through `nemo-speech serve`

Approved 2026-12-09.

## Why

Each phrase runs `nemo-speech transcribe`, which loads the 1.3 GB Orukeet
model every time: 0.7–1.0 s per phrase on the 780M iGPU (Vulkan), most of
it loading.  `nemo-speech serve` keeps the model loaded and answers the same
phrase in about 0.2 s.  Live dictation feels that second on every pause.

## Goals

- Phrases (live, one-shot, `dictate-retranscribe`) are transcribed by a
  local server that dictate starts and stops itself.
- Same text as today: language, `dictate-punctuation 'spoken`, vocabulary.
- Dictation never fails because of the server: fall back to the per-phrase
  run.

## Non-goals

- Meeting speaker labels and `dictate-transcribe-file` stay on the CLI (the
  server would need the diarization model loaded; files can be long).
- Streaming partial text (the server's realtime route) — later, maybe.

## Anti-goals

- Audio leaving the machine, or reachable by other users/programs: the
  server binds 127.0.0.1 and requires a random per-Emacs API key.
- Audio kept longer than today: the WAV is sent and handled exactly as now.

## Approaches

1. **Server + curl (chosen).**  Start `nemo-speech serve` as an Emacs
   subprocess; send each WAV with an async `curl` process.  Fits dictate's
   existing process-and-sentinel style.
2. Server + `url.el`: no curl dependency, but multipart upload is awkward
   and it brings a second async style.
3. Server as a systemd user service: more setup for the user, lifecycle
   outside Emacs.

## Design

- Options: `dictate-server` (t / nil, default t), `dictate-server-port`
  (default 18179; 8080 is llama-swap), `dictate-server-idle-minutes`
  (default 30, nil = until Emacs exits).
- Started on the first transcription when off; while it starts (~1.6 s),
  or when it failed, or curl is missing, phrases use the CLI.  A failed
  start is not retried on every phrase (back off until next dictation).
- Request: `POST /v1/audio/transcriptions`, multipart `file=@WAV`,
  `response_format=text`, `language` when set,
  `automatic_punctuation=false` for `spoken`, `speech_contexts` as JSON
  `[{"phrases": [...]}]` from `dictate--vocabulary`, `Authorization:
  Bearer KEY`.  The key goes to curl via a config on stdin, not argv.
- Server started with `--host 127.0.0.1 --port P --asr-model (dictate--model)
  --no-ui --config FILE`, FILE a 0600 YAML (`http:` / `api-key: KEY`) in
  the private audio folder, so the key is never on a command line; plus `--device` when `dictate-device` is set.
  If the model, device or port changed since it started, restart it.
- Output goes through `dictate--clean` as today; HTTP or curl failure for a
  phrase falls back to the CLI for that phrase (no lost phrases).
- Stopped after the idle time, on `kill-emacs-hook`, and by
  `M-x dictate-server-stop`.  `dictate-check` shows its state.
- Docs: header commentary, README (section + settings table), manual
  (chapter, settings, index entries), `make info`.  Tests with a fake
  server.

## Left to the builder

Exact back-off, how readiness is polled (`/health`), test structure.
