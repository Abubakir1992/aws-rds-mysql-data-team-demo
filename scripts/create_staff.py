"""Add a local Cognito demo account without sending an invitation."""
import argparse
import getpass
import json
import re
import sys
import subprocess

def run(args, payload=None):
    return subprocess.check_output(args, input=None if payload is None else json.dumps(payload), text=True).strip()

p = argparse.ArgumentParser(description=__doc__)
p.add_argument("username")
p.add_argument("--account", required=True)
p.add_argument("--region", default="us-east-1")
a = p.parse_args()
if sys.platform == "win32":
    raise SystemExit("Run this helper in WSL or Linux so the password can be passed over stdin without a file.")
if not re.fullmatch(r"\d{12}", a.account) or not re.fullmatch(r"[A-Za-z0-9_-]{3,48}", a.username):
    p.error("Supply a 12-digit account ID and a demo username (no email address).")
cli = ["aws", "--region", a.region, "--no-cli-pager"]
if run(cli + ["sts", "get-caller-identity", "--query", "Account", "--output", "text"]) != a.account:
    raise SystemExit("AWS account mismatch; no user created.")
pool = run(["terraform", "output", "-raw", "cognito_pool_id"])
if not pool.startswith(a.region + "_"):
    raise SystemExit("Cognito pool region does not match; no user created.")
password = getpass.getpass("New demo staff password: ")
if len(password) < 14 or not all(re.search(rx, password) for rx in (r"[A-Z]",r"[a-z]",r"\d",r"[^A-Za-z0-9]")):
    raise SystemExit("Use at least 14 characters with upper/lowercase, a number and a symbol.")
base = {"UserPoolId":pool,"Username":a.username}
run(cli+["cognito-idp","admin-create-user","--cli-input-json","file:///dev/stdin"], {**base,"MessageAction":"SUPPRESS","TemporaryPassword":password})
run(cli+["cognito-idp","admin-set-user-password","--cli-input-json","file:///dev/stdin"], {**base,"Password":password,"Permanent":True})
run(cli+["cognito-idp","admin-add-user-to-group","--cli-input-json","file:///dev/stdin"], {**base,"GroupName":"data-team"})
print("Created the demo staff user without sending email.")
