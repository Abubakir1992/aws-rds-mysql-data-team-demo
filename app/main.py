"""Standalone Lambda handlers. No PII or request bodies in telemetry."""
import base64
import json
import os
import sys
import ssl
from datetime import datetime, timezone
import re
import uuid
from pathlib import Path

ROOT = Path(__file__).parent
PHONE = re.compile(r"\+?[0-9() .-]{7,30}\Z")
CLIENT = None
READY = False
SCHEMA = """
CREATE TABLE IF NOT EXISTS leads (
  id char(36) CHARACTER SET ascii COLLATE ascii_bin PRIMARY KEY,
  name varchar(100) NOT NULL,
  phone varchar(16) NOT NULL,
  created_at timestamp(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  KEY leads_created_at_idx (created_at DESC, id DESC)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
"""

def send(code, value, mime="application/json"):
    return {
        "statusCode": code,
        "headers": {
            "Content-Type": mime,
            "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff",
            "Referrer-Policy": "no-referrer",
            "Content-Security-Policy": "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; connect-src 'self' *.amazoncognito.com; base-uri 'none'; frame-ancestors 'none'; form-action 'self'",
        },
        "body": json.dumps(value) if mime == "application/json" else value,
    }

def metric(event, result):
    print(json.dumps({"event": event, "result": result}))

def secrets_client():
    global CLIENT
    if CLIENT is None:
        import boto3
        from botocore.config import Config
        CLIENT = boto3.client("secretsmanager", config=Config(connect_timeout=3, read_timeout=5, retries={"total_max_attempts": 2}))
    return CLIENT

def connect():
    if str(ROOT) not in sys.path:
        sys.path.insert(0, str(ROOT))
    import pymysql
    profile = json.loads(secrets_client().get_secret_value(SecretId=os.environ["SECRET_ARN"])["SecretString"])
    tls = ssl.create_default_context(cafile=str(ROOT / "rds-ca-bundle.crt"))
    return pymysql.connect(
        host=os.environ["DB_HOST"], database=os.environ["DB_NAME"],
        user=profile["username"], password=profile["password"],
        ssl=tls, connect_timeout=4, read_timeout=8, write_timeout=8,
        autocommit=True, cursorclass=pymysql.cursors.DictCursor,
        init_command="SET SESSION time_zone = '+00:00'", charset="utf8mb4",
    )

def bootstrap(cursor):
    global READY
    if READY:
        return
    cursor.execute("SELECT GET_LOCK('moto_leads_schema', 5) AS acquired")
    if cursor.fetchone()["acquired"] != 1:
        raise RuntimeError("Schema setup busy")
    try:
        cursor.execute(SCHEMA)
    finally:
        cursor.execute("SELECT RELEASE_LOCK('moto_leads_schema')")
    READY = True

def execute(sql, params=()):
    with connect() as connection, connection.cursor() as cursor:
        bootstrap(cursor)
        cursor.execute(sql, dict(params) if params else None)
        return list(cursor.fetchall()) if cursor.description else []

def normalize(data):
    if not isinstance(data, dict) or not isinstance(data.get("name"), str) or not isinstance(data.get("phone"), str):
        raise ValueError
    name = data["name"].strip()
    raw = data["phone"].strip()
    digits = "".join(x for x in raw if x.isascii() and x.isdigit())
    if not 1 <= len(name) <= 100 or any(ord(x) < 32 for x in name) or not PHONE.fullmatch(raw) or not 7 <= len(digits) <= 15:
        raise ValueError
    # Restrict the public demo to the NANP fictional 555-0100–0199 range.
    if len(digits) == 11 and digits.startswith("1"):
        digits = digits[1:]
    if not re.fullmatch(r"[2-9][0-9]{2}55501[0-9]{2}", digits):
        raise ValueError
    return name, "+1" + digits

def intake(event, _):
    try:
        body = event.get("body") or ""
        if not isinstance(body, str) or len(body) > 4096:
            return send(413, {"error": "Request too large"})
        if event.get("isBase64Encoded"):
            body = base64.b64decode(body, validate=True).decode()
        name, phone = normalize(json.loads(body))
    except (ValueError, UnicodeError):
        metric("submission", "invalid")
        return send(400, {"error": "Use a fictional name and a demo number such as +1 202 555 0100."})
    try:
        execute("INSERT INTO leads (id, name, phone) VALUES (%(id)s, %(name)s, %(phone)s)",
                [("id", str(uuid.uuid4())), ("name", name), ("phone", phone)])
        metric("submission", "stored")
        return send(201, {"ok": True})
    except Exception:
        metric("submission", "database_unavailable")
        return send(503, {"error": "Storage temporarily unavailable. Try again shortly."})

def staff_allowed(event):
    claims = event.get("requestContext", {}).get("authorizer", {}).get("jwt", {}).get("claims", {})
    groups = claims.get("cognito:groups", [])
    if isinstance(groups, str):
        groups = re.split(r'[\s,\[\]"]+', groups)
    return isinstance(groups, list) and claims.get("token_use") == "access" and "data-team" in groups

def viewer(event, _):
    if not staff_allowed(event):
        metric("data_access", "forbidden")
        return send(403, {"error": "Data-team membership required."})
    try:
        if event.get("routeKey") == "GET /api/analytics":
            total = execute("SELECT count(*) AS total FROM leads")
            days = execute("""WITH RECURSIVE days(day) AS (
                SELECT UTC_DATE() - INTERVAL 13 DAY
                UNION ALL SELECT day + INTERVAL 1 DAY FROM days WHERE day < UTC_DATE()
              )
              SELECT CAST(days.day AS CHAR) AS day, COUNT(l.id) AS count
              FROM days LEFT JOIN leads l ON l.created_at >= days.day
                AND l.created_at < days.day + INTERVAL 1 DAY
              GROUP BY days.day ORDER BY days.day""")
            metric("analytics", "read")
            return send(200, {"total": total[0]["total"], "days": days})
        qp = event.get("queryStringParameters") or {}
        raw_cursor = qp.get("before")
        params = []
        clause = ""
        if raw_cursor:
            stamp, separator, ident = raw_cursor.partition("|")
            if not separator:
                raise ValueError
            stamp_dt = datetime.fromisoformat(stamp)
            if stamp_dt.tzinfo is None:
                raise ValueError
            params = [("stamp", stamp_dt.astimezone(timezone.utc).replace(tzinfo=None)), ("cursor_id", str(uuid.UUID(ident)))]
            clause = "WHERE (created_at, id) < (%(stamp)s, %(cursor_id)s)"
        rows = execute(f"""SELECT id, name, phone, created_at
          FROM leads {clause} ORDER BY created_at DESC, id DESC LIMIT 51""", params)
        for row in rows:
            row["created_at"] = row["created_at"].replace(tzinfo=timezone.utc).isoformat()
        last = rows[49] if len(rows) > 50 else None
        metric("data_access", "read")
        return send(200, {"leads": rows[:50], "next": f"{last['created_at']}|{last['id']}" if last else None})
    except ValueError:
        return send(400, {"error": "Invalid page cursor."})
    except Exception:
        metric("data_access", "database_unavailable")
        return send(503, {"error": "Storage temporarily unavailable."})

def image_response(key):
    import boto3
    from botocore.config import Config

    try:
        s3 = boto3.client("s3", region_name=os.environ["IMAGE_REGION"],
                          config=Config(connect_timeout=2, read_timeout=3,
                                        retries={"total_max_attempts": 2}),
                          use_ssl=True)
        response = s3.get_object(Bucket=os.environ["IMAGE_BUCKET"], Key=f"ui/{key}")
        with response["Body"] as body:
            content = body.read(16385)
        if len(content) > 16384:
            raise ValueError("SVG exceeds the size limit")
        result = send(200, content.decode("utf-8"), "image/svg+xml")
        result["headers"]["Cache-Control"] = "public, max-age=300"
        result["headers"]["Content-Security-Policy"] = "default-src 'none'; sandbox"
        return result
    except Exception:
        metric("image", "failed")
        return send(502, {"error": "Image unavailable"})


def web(event, _):
    route = event.get("rawPath")
    if route == "/config":
        return send(200, {"login": os.environ["LOGIN_URL"], "clientId": os.environ["CLIENT_ID"]})
    if route in ("/images/database.svg", "/images/chart-column.svg"):
        return image_response(route.rsplit("/", 1)[1])
    paths = {
        "/": ("index.html", "text/html; charset=utf-8"),
        "/data": ("data.html", "text/html; charset=utf-8"),
        "/app.js": ("app.js", "text/javascript; charset=utf-8"),
        "/style.css": ("style.css", "text/css; charset=utf-8"),
    }
    if route not in paths:
        return send(404, {"error": "Not found"})
    filename, mime = paths[route]
    return send(200, (ROOT / filename).read_text(encoding="utf-8"), mime)
