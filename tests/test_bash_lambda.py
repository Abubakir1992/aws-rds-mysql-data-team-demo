"""Offline Bash handler regression tests using simulated AWS and MySQL executables."""
import base64
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
PERSONAL = (ROOT / "personal-api").is_dir()
HANDLER = ROOT / ("personal-api" if PERSONAL else "app") / "handler.sh"
ID = "12345678-1234-4234-8234-123456789012"

class BashLambda(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        path = Path(self.tmp.name)
        self.log = path / "sql"
        for name, content in {
            "curl": """#!/bin/bash
if [[ "$*" == *secretsmanager* ]]; then
  printf '%s' '{"SecretString":"{\\"username\\":\\"demo\\",\\"password\\":\\"secret\\"}"}'
else
  while (($#)); do
    if [[ "$1" == "-o" ]]; then printf '%s' '<svg xmlns="http://www.w3.org/2000/svg"/>' > "$2"; exit; fi
    shift
  done
fi
""",
            "mariadb": """#!/bin/bash
sql=$(cat)
printf '%s\n' "$sql" >> "$SQL_LOG"
if [[ "${DB_FAIL:-}" == 1 ]]; then exit 1; fi
case "$sql" in
  *'SELECT JSON_OBJECT('*"'total'"*) echo '{"total":2}'; if [[ "$sql" == *'WITH RECURSIVE'* ]]; then echo '{"day":"2026-12-18","count":2}'; fi ;;
  *'WITH RECURSIVE'*) echo '{"day":"2026-12-18","count":2}' ;;
  *'SELECT JSON_OBJECT'*) printf '%s' "${MOCK_ROWS:-}" ;;
esac
"""
        }.items():
            f = path / name
            f.write_text(content)
            f.chmod(0o755)
        self.env = dict(os.environ, PATH=f"{path}:{os.environ['PATH']}",
                        SQL_LOG=str(self.log), AWS_REGION="us-east-1",
                        AWS_ACCESS_KEY_ID="test", AWS_SECRET_ACCESS_KEY="test",
                        AWS_SESSION_TOKEN="test", SECRET_ARN="test", DB_HOST="test",
                        DATABASE="demo", DB_NAME="demo", CLIENT_ID="client",
                        IMAGE_BUCKET="test-bucket", IMAGE_REGION="us-east-1",
                        LOGIN_URL="https://example.invalid")
    def invoke(self, mode, event, code, **env):
        p = subprocess.run(["bash", str(HANDLER), mode], input=json.dumps(event),
                           text=True, capture_output=True, env={**self.env, **env}, check=True)
        result = json.loads(p.stdout)
        self.assertEqual(result["statusCode"], code, p.stdout + p.stderr)
        self.assertNotIn("O'Example", p.stderr)
        self.assertNotIn("test-bucket", p.stderr)
        return result
    def body(self, name="O'Example", phone="2025550100", **kw):
        return {"body":json.dumps({"name":name,"phone":phone,"interest":"Sport","consent":True,"requestId":ID,**kw})}
    def intake(self, payload, code, **env):
        event = {**payload, "httpMethod":"POST","path":"/api/contact"} if PERSONAL else payload
        return self.invoke("handle" if PERSONAL else "intake", event, code, **env)
    def auth(self, group=None, token=None, aud="client"):
        claims={"token_use":token or ("id" if PERSONAL else "access"),"aud":aud,
                "cognito:groups":group or ("[administrators]" if PERSONAL else "[data-team]")}
        return {"httpMethod":"GET","path":"/api/people","requestContext":{"authorizer":({"claims":claims} if PERSONAL else {"jwt":{"claims":claims}})}}
    def read(self,event,code,**env): return self.invoke("handle" if PERSONAL else "viewer",event,code,**env)
    def test_valid_and_sql_safety(self):
        self.intake(self.body(),202 if PERSONAL else 201)
        sql=self.log.read_text()
        self.assertNotIn("O'Example",sql)
        self.assertIn("4f274578616d706c65",sql)
    def test_invalid_inputs(self):
        for payload in (self.body(name=""),self.body(phone="oops"),self.body(name="a\nb"), {"body":"not json"}):
            self.intake(payload,400)
        self.assertFalse(self.log.exists())
    def test_oversize(self):
        self.intake({"body":"x"*4097},400 if PERSONAL else 413)
    def test_db_failure(self):
        self.intake(self.body(),503,DB_FAIL="1")
    def test_wrong_access(self):
        for event in (self.auth(group="other"),self.auth(token="wrong"),self.auth(group="administrators-extra" if PERSONAL else "data-team-extra"),self.auth(group="[administra[tors]]" if PERSONAL else "[data-[team]]")):
            self.read(event,403)
        if PERSONAL: self.read(self.auth(aud="other"),403)
        self.assertFalse(self.log.exists())
    def test_empty_results_and_invalid_cursor(self):
        result=self.read(self.auth(),200)
        self.assertEqual(json.loads(result["body"])["people" if PERSONAL else "leads"],[])
        self.read({**self.auth(),"queryStringParameters":{"cursor" if PERSONAL else "before":"invalid"}},400)
    def test_pagination(self):
        row={"request_id" if PERSONAL else "id":ID,"name":"Demo","phone":"2025550100","created_at":"2026-12-18T00:00:00.000000+00:00"}
        result=self.read(self.auth(),200,MOCK_ROWS="\n".join(json.dumps(row) for _ in range(51)))
        body=json.loads(result["body"])
        self.assertEqual(len(body["people" if PERSONAL else "leads"]),50)
        self.assertIn(ID,body["next_cursor" if PERSONAL else "next"])
    @unittest.skipIf(PERSONAL,"data demo only")
    def test_web_analytics_and_base64(self):
        raw=self.body()["body"]
        self.intake({"body":base64.b64encode(raw.encode()).decode(),"isBase64Encoded":True},201)
        for path in ("/","/data","/app.js","/style.css","/config","/images/database.svg"):
            self.invoke("web",{"rawPath":path},200)
        self.invoke("web",{"rawPath":"/../.env"},404)
        result=self.read({**self.auth(),"routeKey":"GET /api/analytics"},200)
        self.assertEqual(json.loads(result["body"])["total"],2)
    @unittest.skipUnless(PERSONAL,"personal API only")
    def test_personal_route_and_consent(self):
        self.intake(self.body(consent=False),400)
        self.invoke("handle",{"httpMethod":"GET","path":"/random"},404)

if __name__=="__main__": unittest.main()
