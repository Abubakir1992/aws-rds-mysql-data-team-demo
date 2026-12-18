"""Read-only account and RDS MySQL capacity checks; makes no resource changes."""
import argparse
import json
import re
import subprocess

p = argparse.ArgumentParser(description=__doc__)
p.add_argument("--account", required=True)
p.add_argument("--region", default="us-east-1")
p.add_argument("--data-region", default="us-west-2")
p.add_argument("--mysql", default="8.4")
a = p.parse_args()
if a.region == a.data_region or not re.fullmatch(r"\d{12}", a.account):
    p.error("Supply a valid account ID and two different regions.")
def aws(region, *args):
    return json.loads(subprocess.check_output(["aws","--region",region,"--no-cli-pager",*args,"--output","json"],text=True))
if aws(a.region,"sts","get-caller-identity")["Account"] != a.account:
    raise SystemExit("AWS account mismatch.")
for region, minimum in ((a.region,2),(a.data_region,1)):
    az = aws(region,"ec2","describe-availability-zones", "--filters","Name=state,Values=available","Name=opt-in-status,Values=opt-in-not-required")
    if len(az["AvailabilityZones"]) < minimum:
        raise SystemExit(f"Not enough available standard AZs in {region}")
    print(f"{region}: availability zones checked")
rows = aws(a.region,"rds","describe-orderable-db-instance-options","--engine","mysql","--db-instance-class","db.t4g.micro")
valid = sorted({row["EngineVersion"] for row in rows["OrderableDBInstanceOptions"] if row["EngineVersion"] == a.mysql or row["EngineVersion"].startswith(a.mysql+".")})
if not valid:
    raise SystemExit(f"RDS MySQL {a.mysql} on db.t4g.micro is not orderable in {a.region}.")
print(f"Compatible minor versions: {', '.join(valid)}")
