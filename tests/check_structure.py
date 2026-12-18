"""Offline structure checks. These do not replace Terraform provider validation."""
from pathlib import Path
import hcl2

root = Path(__file__).resolve().parents[1]
docs = [hcl2.load(p.open(encoding="utf-8")) for p in root.glob("*.tf")]
resources = {}
for doc in docs:
    for entry in doc.get("resource", []):
        for kind, maps in entry.items():
            for name, value in maps.items():
                resources[kind.strip('"'),name.strip('"')] = value
for kind, _ in resources:
    assert not kind.startswith(("aws_sns_", "aws_sqs_", "aws_cloudwatch_event_", "aws_scheduler_", "aws_ses_", "aws_rds_cluster")), kind
for required in (("aws_db_instance","leads"),("aws_vpc_endpoint","secrets"),("aws_instance","team"),("aws_efs_file_system","team"),("aws_cloudtrail","account"),("aws_s3_bucket","logs"),("aws_kinesis_firehose_delivery_stream","team"),("aws_cloudwatch_dashboard","project")):
    assert required in resources, required
db = resources["aws_db_instance","leads"]
assert db["engine"].strip('"') == "mysql"
for key in ("publicly_accessible",):
    assert str(db[key]).lower() == "false"
for key in ("storage_encrypted","manage_master_user_password"):
    assert str(db[key]).lower() == "true"
assert "region" in resources["aws_instance","team"]
assert "ebs_block_device" in resources["aws_instance","team"]
assert str(resources["aws_cloudwatch_metric_alarm","project"]["actions_enabled"]).lower() == "false"
assert ("aws_cloudwatch_log_group","mysql") in resources
assert "authorization_scopes" in resources["aws_apigatewayv2_route","app"]
hcl2.load((root / "tests" / "stack.tftest.hcl").open(encoding="utf-8"))
print(f"Offline assertions passed across {len(resources)} Terraform resources.")
