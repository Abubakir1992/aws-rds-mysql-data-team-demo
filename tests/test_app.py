import base64
import io
import json
import os
import unittest
from datetime import datetime
from contextlib import redirect_stdout
from unittest.mock import patch
from app import main

AUTH = {"requestContext":{"authorizer":{"jwt":{"claims":{"token_use":"access", "cognito:groups":"[data-team]"}}}}}
def event(val): return {"body": json.dumps(val)}

class AppTest(unittest.TestCase):
    def test_intake_normalizes_and_makes_no_pii_logs(self):
        buf = io.StringIO()
        with patch.object(main, "execute") as db, redirect_stdout(buf):
            result = main.intake(event({"name": " Demo Person ", "phone": "+1 (202) 555-0100"}), None)
        self.assertEqual(result["statusCode"], 201)
        sql, parameters = db.call_args.args
        self.assertIn("%(phone)s", sql)
        self.assertIn(("phone", "+12025550100"), parameters)
        self.assertNotIn("202", buf.getvalue())
        self.assertNotIn("Demo Person", buf.getvalue())

    def test_sql_literal_never_interpolated(self):
        fake = "O'Example"
        with patch.object(main, "execute") as db:
            self.assertEqual(main.intake(event({"name":fake,"phone":"2025550100"}), None)["statusCode"],201)
        self.assertNotIn(fake, db.call_args.args[0])

    def test_bad_input_and_extended_body(self):
        for data in [[], {"name":"x","phone":"letters"}, {"name":"x\nxx","phone":"2025550100"}, {"name":"x","phone":"555"}, {"name":"x","phone":"2025552444"}]:
            with patch.object(main, "execute") as db:
                self.assertEqual(main.intake(event(data),None)["statusCode"],400)
                db.assert_not_called()
        self.assertEqual(main.intake({"body":"a"*4097},None)["statusCode"],413)

    def test_base64_body(self):
        sample = event({"name":"Demo","phone":"2025550100"})
        with patch.object(main,"execute") as db:
            self.assertEqual(main.intake({"body":base64.b64encode(sample["body"].encode()).decode(),"isBase64Encoded":True},None)["statusCode"],201)
            db.assert_called_once()

    def test_infrastructure_exception_stays_private(self):
        buf = io.StringIO()
        with patch.object(main, "execute", side_effect=RuntimeError("private payload value")), redirect_stdout(buf):
            r = main.intake(event({"name":"Demo","phone":"2025550100"}),None)
        self.assertEqual(r["statusCode"],503)
        self.assertNotIn("private payload",r["body"] + buf.getvalue())

    def test_access_requires_group_and_access_token(self):
        for claims in ({},{"token_use":"id","cognito:groups":"[data-team]"},{"token_use":"access","cognito:groups":"data-team-extra"}):
            with patch.object(main,"execute") as db:
                self.assertEqual(main.viewer({"requestContext":{"authorizer":{"jwt":{"claims":claims}}}},None)["statusCode"],403)
                db.assert_not_called()

    def test_authorized_view_and_analytics(self):
        with patch.object(main, "execute", return_value=[{"name":"Demo","phone":"2025550100","created_at":datetime(2026,12,18)}]):
            self.assertEqual(len(json.loads(main.viewer(AUTH,None)["body"])["leads"]),1)
        with patch.object(main, "execute", side_effect=[[{"total":2}],[{"day":"2026-12-18","count":2}]]):
            r=main.viewer({**AUTH,"routeKey":"GET /api/analytics"},None)
            self.assertEqual(json.loads(r["body"])["total"],2)
            self.assertNotIn("phone",r["body"])

    def test_cursor_bad_and_pagination(self):
        with patch.object(main,"execute") as db:
            self.assertEqual(main.viewer({**AUTH,"queryStringParameters":{"before":"invalid"}},None)["statusCode"],400)
            db.assert_not_called()
        identity = "12345678-1234-1234-1234-123456789012"
        stamp = "2026-12-18T00:00:00.000000Z"
        mock_rows = [{"id":identity,"created_at":datetime(2026,12,18)} for _ in range(51)]
        with patch.object(main,"execute",return_value=mock_rows) as db:
            out=json.loads(main.viewer({**AUTH,"queryStringParameters":{"before":stamp+"|"+identity}},None)["body"])
            self.assertEqual(len(out["leads"]),50)
            self.assertEqual(out["next"],"2026-12-18T00:00:00+00:00|"+identity)
            self.assertIn(("cursor_id", identity),db.call_args.args[1])

    def test_ddl_uses_mysql_named_lock(self):
        from unittest.mock import Mock
        with patch.object(main,"READY",False):
            cursor = Mock()
            cursor.fetchone.return_value = {"acquired":1}
            main.bootstrap(cursor)
            main.bootstrap(cursor)
            self.assertEqual(cursor.execute.call_count,3)
            self.assertIn("GET_LOCK",cursor.execute.call_args_list[0].args[0])
            self.assertIn("CREATE TABLE IF NOT EXISTS",cursor.execute.call_args_list[1].args[0])
            self.assertIn("RELEASE_LOCK",cursor.execute.call_args_list[2].args[0])

    def test_html_routes_have_no_payload_preloaded(self):
        for path in ["/", "/data", "/app.js", "/style.css"]:
            r=main.web({"rawPath":path},None)
            self.assertEqual(r["statusCode"],200)
            self.assertEqual(r["headers"]["Cache-Control"],"no-store")
            self.assertNotIn("2025550100",r["body"])
        self.assertEqual(main.web({"rawPath":"/../.env"},None)["statusCode"],404)

if __name__ == "__main__":
    unittest.main()
