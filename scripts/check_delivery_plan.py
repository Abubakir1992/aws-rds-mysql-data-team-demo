"""Check a private Terraform plan and print only safe aggregate action counts."""
import json
import sys

MARKER_ADDRESS = "terraform_data.github_sandbox_owner"
STATE_KEY = "github-sandbox/gha-data-demo/terraform.tfstate"
PROJECT = "gha-data-demo"


def summarize(plan, operation, account_id):
    if operation not in {"plan", "deploy", "destroy"}:
        raise ValueError("Unexpected plan operation")
    root = ((plan.get("prior_state") or {}).get("values") or {}).get("root_module") or {}
    pending = [root]
    existing = []
    while pending:
        module = pending.pop()
        existing.extend(r for r in module.get("resources", []) if r.get("mode") == "managed")
        pending.extend(module.get("child_modules", []))
    expected = {"account": account_id, "project": PROJECT, "state_key": STATE_KEY}
    markers = [
        r for r in root.get("resources", [])
        if r.get("mode") == "managed" and r["address"] == MARKER_ADDRESS
    ]
    if existing and (len(markers) != 1 or markers[0].get("values", {}).get("input") != expected):
        raise ValueError("Existing Terraform state does not match this GitHub sandbox")

    managed = [r for r in plan["resource_changes"] if r.get("mode") == "managed"] if "resource_changes" in plan else []
    actions = [r["change"]["actions"] for r in managed]
    if operation == "deploy" and any(a not in (["no-op"], ["create"]) for a in actions):
        raise ValueError("Deploy is create-only: the plan includes an update or deletion")
    if operation == "destroy":
        if any(a not in (["no-op"], ["delete"]) for a in actions):
            raise ValueError("Destroy plan includes actions other than deletion")
        if ["delete"] in actions and not markers:
            raise ValueError("Refusing to delete resources without the sandbox state marker")

    return {a: sum(a in change for change in actions) for a in ("create", "update", "delete")}


if __name__ == "__main__":
    try:
        print(json.dumps(summarize(json.load(sys.stdin), sys.argv[1], sys.argv[2])))
    except ValueError as error:
        if type(error) is ValueError:
            sys.exit(str(error))
        sys.exit("Terraform plan could not be parsed")
    except (TypeError, KeyError, IndexError):
        sys.exit("Terraform plan could not be checked")
