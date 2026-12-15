"""Regression tests for the source home's identity in generated cleanup plans."""
import unittest

from scripts.build_cleanup_plan import build_plan


class HomeScopeTests(unittest.TestCase):
    def setUp(self):
        self.home_id = "00000000-0000-0000-0000-000000000001"
        self.other_id = "00000000-0000-0000-0000-000000000002"
        self.export = {
            "homeUniqueIdentifier": self.home_id,
            "homeName": "Stockholm",
            "automations": [
                {"uniqueIdentifier": "trigger", "name": "Old rule", "enabled": False}
            ],
            "scenes": [],
        }

    def test_scoped_plan_preserves_cleanup_targets(self):
        plan = build_plan(self.export)
        self.assertEqual(plan["homeUniqueIdentifier"], self.home_id)
        self.assertEqual(plan["homeName"], "Stockholm")
        self.assertEqual(plan["deleteTriggers"], [
            {"id": "trigger", "name": "Old rule", "reason": "disabled"}
        ])

    def test_other_home_generates_distinct_scope(self):
        other = dict(self.export, homeUniqueIdentifier=self.other_id, homeName="Lund")
        self.assertNotEqual(build_plan(other)["homeUniqueIdentifier"],
                            build_plan(self.export)["homeUniqueIdentifier"])

    def test_legacy_export_does_not_invent_scope(self):
        self.export.pop("homeUniqueIdentifier")
        self.export.pop("homeName")
        plan = build_plan(self.export)
        self.assertNotIn("homeUniqueIdentifier", plan)
        self.assertNotIn("homeName", plan)

    def test_unresolved_home_id_is_rejected(self):
        self.export.pop("homeUniqueIdentifier")
        self.export["_missingUUIDFields"] = ["homeUniqueIdentifier"]
        with self.assertRaisesRegex(ValueError, "no resolved home UUID"):
            build_plan(self.export)


if __name__ == "__main__":
    unittest.main()
