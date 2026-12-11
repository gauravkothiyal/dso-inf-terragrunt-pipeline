"""The digest is what humans and Claude see; it must never carry secret values."""
import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scripts"))
import plan_digest  # noqa: E402


def change(actions, before, after, **extra):
    return {"address": "aws_db_instance.db", "type": "aws_db_instance", "name": "db",
            "change": dict({"actions": actions, "before": before, "after": after, "after_unknown": {}}, **extra)}


class DigestTest(unittest.TestCase):
    def attrs(self, rc):
        return {a["attr"]: a for a in plan_digest.digest({"resource_changes": [rc]})["changes"][0]["attributes"]}

    def test_sensitive_marked_value_is_redacted(self):
        a = self.attrs(change(["update"], {"master_password": "a"}, {"master_password": "b"},
                              after_sensitive={"master_password": True}))
        self.assertEqual(a["master_password"]["after"], "<redacted>")

    def test_secret_like_name_is_redacted_even_unmarked(self):
        a = self.attrs(change(["update"], {"api_token": "x1"}, {"api_token": "x2"}))
        self.assertEqual(a["api_token"]["after"], "<redacted>")

    def test_high_entropy_value_is_redacted(self):
        a = self.attrs(change(["update"], {"description": "old"}, {"description": "Zx9Qk2Lm8Rt4Vw7Yp3Nb6Hc1Jd5Fg0"}))
        self.assertEqual(a["description"]["after"], "<redacted>")

    def test_plain_values_survive(self):
        a = self.attrs(change(["update"], {"instance_class": "db.r6g.large"}, {"instance_class": "db.r6g.xlarge"}))
        self.assertEqual(a["instance_class"]["after"], "db.r6g.xlarge")

    def test_replace_is_labelled_with_paths(self):
        d = plan_digest.digest({"resource_changes": [change(["delete", "create"], {}, {}, replace_paths=[["engine"]])]})
        self.assertEqual(d["changes"][0]["action"], "replace")
        self.assertEqual(d["counts"]["replace"], 1)

    def test_no_op_is_no_changes(self):
        self.assertTrue(plan_digest.digest({"resource_changes": [change(["no-op"], {}, {})]})["no_changes"])


if __name__ == "__main__":
    unittest.main()
