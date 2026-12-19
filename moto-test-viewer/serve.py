"""Loopback-only viewer. Public requests and request URLs are never logged."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parent / "web"
PORT = 8766
API = "http://127.0.0.1:8765"
LOCAL_HOST = "127.0.0.1:8766"
AWS_HOST = "localhost:8766"
AWS_API = re.compile(r"https://[a-z0-9]+\.execute-api\.[a-z0-9-]+\.amazonaws\.com")
COGNITO = re.compile(r"https://[a-z0-9-]+\.auth\.[a-z0-9-]+\.amazoncognito\.com")
ROUTES = {
    "/": ("index.html", "text/html; charset=utf-8"),
    "/viewer.mjs": ("viewer.mjs", "application/javascript; charset=utf-8"),
    "/style.css": ("style.css", "text/css; charset=utf-8"),
}


def runtime_config(config_file=None, local_fixture_token=None):
    if config_file is None:
        if not isinstance(local_fixture_token, str) or not re.fullmatch(r"[a-z-]{8,64}", local_fixture_token):
            raise ValueError("A local fixture token is required in development")
        return {"mode": "local", "api": API, "fixtureToken": local_fixture_token}
    config = json.loads(Path(config_file).read_text(encoding="utf-8"))
    if (set(config) != {"mode", "api", "cognito", "clientId"} or not all(isinstance(x, str) for x in config.values())
            or config["mode"] != "aws" or not AWS_API.fullmatch(config["api"])
            or not COGNITO.fullmatch(config["cognito"]) or not re.fullmatch(r"[a-z0-9]{10,64}", config["clientId"])):
        raise ValueError("Invalid hosted viewer configuration")
    return config


def handler(config):
    host = AWS_HOST if config["mode"] == "aws" else LOCAL_HOST
    origins = " ".join([config["api"], config["cognito"]] if config["mode"] == "aws" else [API])

    class ViewerHandler(BaseHTTPRequestHandler):
        def log_request(self, code="-", size="-"):
            print(json.dumps({"event": "viewer_http", "status": int(code) if str(code).isdigit() else 0}), flush=True)

        def log_message(self, *_args):
            pass

        def _reply(self, status, payload, content_type):
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(payload)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("Referrer-Policy", "no-referrer")
            self.send_header("Content-Security-Policy", "default-src 'none'; script-src 'self'; style-src 'self'; "
                             f"connect-src 'self' {origins}; base-uri 'none'; frame-ancestors 'none'; form-action 'none'")
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(payload)

        def do_GET(self):
            if self.headers.get_all("Host") != [host]:
                return self._reply(400, b"Invalid host", "text/plain")
            try:
                path = urlsplit(self.path).path
            except ValueError:
                return self._reply(400, b"Invalid path", "text/plain")
            if path == "/config.json":
                return self._reply(200, json.dumps(config).encode("utf-8"), "application/json")
            if path not in ROUTES:
                return self._reply(404, b"Not found", "text/plain")
            filename, content_type = ROUTES[path]
            return self._reply(200, (ROOT / filename).read_bytes(), content_type)

        do_HEAD = do_GET
    return ViewerHandler


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--development", action="store_true", help="Explicit loopback-only fixture mode")
    mode.add_argument("--config", help="Path to strict hosted config; never accepts local fixture credentials")
    parser.add_argument("--fixture-token", help="Synthetic local-only fixture token; never allowed in AWS mode")
    args = parser.parse_args()
    if args.development != bool(args.fixture_token):
        parser.error("--fixture-token is required for development and forbidden for AWS mode")
    with ThreadingHTTPServer(("127.0.0.1", PORT), handler(runtime_config(args.config, args.fixture_token))) as server:
        print(json.dumps({"event": "viewer_started", "mode": "local" if args.development else "aws"}), flush=True)
        server.serve_forever()
