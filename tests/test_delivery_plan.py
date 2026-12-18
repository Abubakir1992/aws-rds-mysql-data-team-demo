"""Exercise the policy against saved-plan JSON shapes, with no AWS access."""
import unittest

from scripts.check_delivery_plan import MARKER_ADDRESS, PROJECT, STATE_KEY, summarize

ACCOUNT = "123456789012"
MARKER = {
    "address": MARKER_ADDRESS,
    "mode": "managed",
    "values": {"input": {"account": ACCOUNT, "project": PROJECT, "state_key": STATE_KEY}},
}
RESOURCE = {"address": "aws_db_instance.demo", "mode": "managed"}


def plan(*actions, existing=(), child=()):
    return {
        "prior_state": {
            "values": {
                "root_module": {
                    "resources": list(existing),
                    "child_modules": [{"resources": list(child)}],
                }
            }
        },
        "resource_changes": [{"mode": "managed", "change": {"actions": a}} for a in actions],
    }


class DeliveryPlanTests(unittest.TestCase):
    def test_new_create_only_plan(self):
        self.assertEqual(summarize(plan(["create"]), "deploy", ACCOUNT),
                         {"create": 1, "update": 0, "delete": 0})

    def test_plan_counts_replacement(self):
        self.assertEqual(summarize(plan(["delete", "create"]), "plan", ACCOUNT),
                         {"create": 1, "update": 0, "delete": 1})

    def test_rejects_unsafe_deploy(self):
        for actions in (["update"], ["delete"], ["delete", "create"], ["create", "delete"]):
            with self.subTest(actions=actions), self.assertRaisesRegex(ValueError, "create-only"):
                summarize(plan(["create"], actions, existing=[MARKER, RESOURCE]), "deploy", ACCOUNT)

    def test_destroy_requires_owner(self):
        with self.assertRaisesRegex(ValueError, "does not match"):
            summarize(plan(["delete"], existing=[RESOURCE]), "destroy", ACCOUNT)
        with self.assertRaisesRegex(ValueError, "does not match"):
            summarize(plan(["delete"], existing=[MARKER, RESOURCE]), "destroy", "999999999999")
        with self.assertRaisesRegex(ValueError, "without the sandbox state marker"):
            summarize(plan(["delete"]), "destroy", ACCOUNT)

    def test_handles_nested_resources_without_trusting_them(self):
        with self.assertRaisesRegex(ValueError, "does not match"):
            summarize(plan(["no-op"], child=[RESOURCE]), "deploy", ACCOUNT)

    def test_only_deletes_owned_sandbox(self):
        self.assertEqual(summarize(plan(["delete"], ["no-op"], existing=[MARKER, RESOURCE]), "destroy", ACCOUNT),
                         {"create": 0, "update": 0, "delete": 1})
        with self.assertRaisesRegex(ValueError, "other than deletion"):
            summarize(plan(["delete"], ["create"], existing=[MARKER, RESOURCE]), "destroy", ACCOUNT)

    def test_empty_destroy_is_noop(self):
        self.assertEqual(summarize(plan(), "destroy", ACCOUNT),
                         {"create": 0, "update": 0, "delete": 0})
