"""Exercise the production workflow readiness predicate, without booting a simulator."""
import ast
from pathlib import Path
import textwrap
import unittest

ROOT = Path(__file__).resolve().parents[1]
workflow = (ROOT / ".github/workflows/final-bundle25.yml").read_text()
start = "          python3 - <<'PYPROVISION'\n"
source = textwrap.dedent(workflow.split(start, 1)[1].split("          PYPROVISION", 1)[0])
tree = ast.parse(source)
scope = {}
for node in tree.body:
    if isinstance(node, ast.FunctionDef) and node.name in ("records", "available"):
        exec(compile(ast.Module(body=[node], type_ignores=[]), "workflow-helper", "exec"), scope)
checks = [
    node.test for node in ast.walk(tree)
    if isinstance(node, ast.If) and isinstance(node.test, ast.UnaryOp)
    and isinstance(node.test.op, ast.Not) and isinstance(node.test.operand, ast.Call)
    and isinstance(node.test.operand.func, ast.Name) and node.test.operand.func.id == "any"
    and "udid" in ast.unparse(node.test)
]
assert len(checks) == 1, "Expected the single production simulator readiness predicate"
predicate = compile(ast.Expression(body=checks[0]), "workflow-readiness", "eval")
UDID = "B0C09429-ABA9-45D7-A43C-9571C6C3EF65"


def ready(device, records):
    return not eval(predicate, dict(scope, device=device, groups=[records]))


class ReadinessUDID(unittest.TestCase):
    def test_mixed_case_and_whitespace_on_both_sides(self):
        for expected in (UDID, UDID.lower(), " \t" + UDID.lower() + "\n"):
            for actual in (UDID, UDID.lower(), "b0C09429-aBA9-45d7-A43c-9571c6c3eF65", " \t" + UDID + "\n"):
                with self.subTest(expected=expected, actual=actual):
                    self.assertTrue(ready(expected, [{"udid": actual, "state": "Booted", "isAvailable": True}]))

    def test_different_device_still_fails(self):
        self.assertFalse(ready(UDID, [{"udid": "50B07378-2716-40F9-AF29-2C271B19E150", "state": "Booted"}]))

    def test_shutdown_or_unavailable_device_still_fails(self):
        for record in (
            {"udid": UDID.lower(), "state": "Shutdown"},
            {"udid": UDID, "state": "Booted", "isAvailable": False},
            {"udid": UDID, "state": "Booted", "availabilityError": "missing"},
        ):
            with self.subTest(record=record):
                self.assertFalse(ready(UDID, [record]))

    def test_empty_or_malformed_records_still_fail(self):
        for records in ([], [None], [{}], [{"udid": None, "state": "Booted"}],
                        [{"udid": 123, "state": "Booted"}], [{"state": "Booted"}]):
            with self.subTest(records=records):
                self.assertFalse(ready(UDID, records))


if __name__ == "__main__":
    unittest.main(verbosity=2)
