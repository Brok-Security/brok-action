#!/usr/bin/env python3
"""A stand-in for Brok's ingest host, for the tests.

Answers the two addresses the plugin talks to and writes every request it received to a log, so a
test can assert not only what the plugin printed but whether it sent anything at all. Binds a free
port and prints it, so tests can run side by side.

Environment:
  STUB_LOG          file to append "METHOD PATH" to, one request per line
  STUB_SECRET       the client secret it accepts (default "s3cret")
  STUB_PUSH_STATUS  what POST /ingest/sboms answers (default 202)
  STUB_DUPLICATE    "true" to answer as a repeat push
  STUB_TOKEN        the access token to hand out, for proving a malformed one is refused
  STUB_TOKEN_BODY   the whole token answer, verbatim, control characters and all
"""
import base64
import json
import os
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOG = os.environ.get("STUB_LOG", "/dev/null")
SECRET = os.environ.get("STUB_SECRET", "s3cret")
PUSH_STATUS = int(os.environ.get("STUB_PUSH_STATUS", "202"))
DUPLICATE = os.environ.get("STUB_DUPLICATE", "") == "true"
TOKEN = "stub-access-token"


def note(line):
    with open(LOG, "a") as f:
        f.write(line + "\n")


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):  # quiet
        pass

    def answer(self, status, payload):
        body = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        path = self.path.split("?", 1)[0]
        note("POST " + self.path)
        length = int(self.headers.get("Content-Length", 0) or 0)
        body = self.rfile.read(length) if length else b""

        if path == "/oauth2/token":
            auth = self.headers.get("Authorization", "")
            ok = False
            if auth.startswith("Basic "):
                decoded = base64.b64decode(auth[6:]).decode("utf-8", "replace")
                ok = decoded.split(":", 1)[-1] == SECRET
            if not ok:
                return self.answer(401, {"error": "invalid_client"})
            if b"scope=sbom" not in body:
                return self.answer(400, {"error": "invalid_scope"})
            raw = os.environ.get("STUB_TOKEN_BODY")
            if raw is not None:
                # Deliberately not JSON-encoded, so a test can put a real control character in the
                # answer - which conforming JSON cannot carry, and a hostile host need not.
                body = raw.encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                return self.wfile.write(body)
            token = os.environ.get("STUB_TOKEN", TOKEN)
            return self.answer(200, {"access_token": token, "token_type": "Bearer",
                                     "expires_in": 300})

        if path == "/ingest/sboms":
            if self.headers.get("Authorization") != "Bearer " + TOKEN:
                return self.answer(401, {"message": "not a pipeline token"})
            if PUSH_STATUS >= 300:
                return self.answer(PUSH_STATUS, {"message": "refused by the stub"})
            if b'"bomFormat"' not in body:
                return self.answer(400, {"message": "This is not CycloneDX JSON."})
            return self.answer(PUSH_STATUS, {"releaseId": 42, "components": 3,
                                             "duplicate": DUPLICATE})

        return self.answer(404, {"message": "no such address"})


if __name__ == "__main__":
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    print(server.server_address[1], flush=True)
    sys.stderr.close()
    server.serve_forever()
