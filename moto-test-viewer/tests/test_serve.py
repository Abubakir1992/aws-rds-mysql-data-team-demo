import contextlib
import http.client
from http.server import ThreadingHTTPServer
import io
import json
import tempfile
import threading
import unittest
from pathlib import Path
import serve

AWS = {"mode": "aws", "api": "https://fixture123.execute-api.us-east-1.amazonaws.com",
       "cognito": "https://fixture-test.auth.us-east-1.amazoncognito.com", "clientId": "examplefixtureid"}


class ServerTest(unittest.TestCase):
    def request(self, config, path, host, extra=None):
        with contextlib.redirect_stdout(io.StringIO()) as output:
            with ThreadingHTTPServer(("127.0.0.1", 0), serve.handler(config)) as server:
                thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.01}, daemon=True)
                thread.start()
                try:
                    connection = http.client.HTTPConnection("127.0.0.1", server.server_port, timeout=2)
                    connection.request("GET", path, headers={"Host": host, **(extra or {})})
                    response = connection.getresponse()
                    result = (response.status, dict(response.headers), response.read())
                    connection.close()
                finally:
                    server.shutdown()
                    thread.join(1)
        self.assertEqual(json.loads(output.getvalue()), {"event": "viewer_http", "status": result[0]})
        return result

    def test_aws_callback_never_logs_code_path_or_header(self):
        status, headers, html = self.request(AWS, "/?code=NEVER_LOG&state=NEVER_LOG", serve.AWS_HOST,
                                             {"Authorization": "Bearer NEVER_LOG", "Referer": "NEVER_LOG"})
        self.assertEqual(status, 200)
        self.assertEqual(headers["Cache-Control"], "no-store")
        self.assertEqual(headers["Referrer-Policy"], "no-referrer")
        self.assertIn("https://fixture123.execute-api.us-east-1.amazonaws.com", headers["Content-Security-Policy"])
        self.assertNotIn(b"NEVER_LOG", html)
        self.assertIn(b"Signed out.", html)
        self.assertIn(b'<tbody id="rows"></tbody>', html)

    def test_host_and_route_allowlists(self):
        for host in ("evil.example", serve.LOCAL_HOST):
            self.assertEqual(self.request(AWS, "/", host)[0], 400)
        for route in ("/api/test-contacts", "/.terraform/terraform.tfstate", "/../../serve.py"):
            self.assertEqual(self.request(AWS, route, serve.AWS_HOST)[0], 404)

    def test_dev_and_hosted_config_are_disjoint(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "config.json"
            path.write_text(json.dumps(AWS))
            self.assertEqual(serve.runtime_config(path), AWS)
            self.assertNotIn("fixtureToken", json.loads(self.request(AWS, "/config.json", serve.AWS_HOST)[2]))
            local = serve.runtime_config(local_fixture_token="local-synthetic-reader")
            self.assertEqual(self.request(local, "/", serve.LOCAL_HOST)[0], 200)
            path.write_text(json.dumps({**AWS, "fixtureToken": "bad"}))
            with self.assertRaises(ValueError):
                serve.runtime_config(path)
            path.write_text(json.dumps({**AWS, "api": serve.API}))
            with self.assertRaises(ValueError):
                serve.runtime_config(path)
