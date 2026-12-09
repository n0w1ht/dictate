"""A stand-in for `nemo-speech serve', for dictate's speech server tests.

Run as: fake-server.py DIR serve --port N --config FILE ...
It answers GET /health, and POST /v1/audio/transcriptions when the
bearer token matches the api-key in FILE.  Each request's form fields
are appended to DIR/requests as one JSON line (the file as "@SIZE").
The answer is DIR/server-text, with status DIR/server-status (200),
after DIR/server-delay seconds (none).
"""

import json
import os
import sys
import time
from email.parser import BytesParser
from email.policy import default
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

DIR = sys.argv[1]
ARGS = sys.argv[2:]
PORT = int(ARGS[ARGS.index("--port") + 1])
KEY = None
with open(ARGS[ARGS.index("--config") + 1], encoding="utf-8") as config:
    for line in config:
        line = line.strip()
        if line.startswith("api-key:"):
            KEY = line.split(":", 1)[1].strip()


def setting(name, fallback=None):
    path = os.path.join(DIR, name)
    if not os.path.exists(path):
        return fallback
    with open(path, encoding="utf-8") as f:
        return f.read().strip()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def answer(self, status, text):
        body = text.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/health":
            self.answer(200, '{"status":"ok"}')
        else:
            self.answer(404, "")

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        if self.headers.get("Authorization") != "Bearer " + str(KEY):
            self.answer(401, '{"error":{"message":"missing or invalid bearer token"}}')
            return
        message = BytesParser(policy=default).parsebytes(
            b"Content-Type: " + self.headers["Content-Type"].encode() + b"\r\n\r\n" + body)
        fields = {}
        for part in message.iter_parts():
            name = part.get_param("name", header="content-disposition")
            data = part.get_payload(decode=True)
            fields[name] = ("@%d" % len(data)) if part.get_filename() else data.decode("utf-8")
        with open(os.path.join(DIR, "requests"), "a", encoding="utf-8") as log:
            log.write(json.dumps(fields) + "\n")
        delay = setting("server-delay")
        if delay:
            time.sleep(float(delay))
        self.answer(int(setting("server-status", "200")), setting("server-text", "") + "\n")


ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
