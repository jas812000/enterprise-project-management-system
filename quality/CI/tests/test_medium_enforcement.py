"""Regression coverage for medium-and-above scanner enforcement."""
import contextlib
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from quality.CI.gate import policy_engine
from quality.CI.gate.parsers import pylint, semgrep


class MediumEnforcementTest(unittest.TestCase):
    """Check native findings, policy decisions and enforcement exit codes."""

    def check_decision(self, root, result, expected):
        """Run the real policy engine without modifying production artifacts."""
        output = root / "evaluated.json"
        with patch.object(policy_engine, "load_normalized", return_value=([result], {})), \
                patch.object(policy_engine, "EVALUATED_DIR", root), \
                patch.object(policy_engine, "OUTPUT_FILE", output), \
                contextlib.redirect_stdout(io.StringIO()):
            with self.assertRaises(SystemExit) as raised:
                policy_engine.main()
        self.assertEqual(int(expected), raised.exception.code)
        evaluated = json.loads(output.read_text(encoding="utf-8"))
        self.assertEqual(expected, evaluated["overall_block"])
        record = evaluated["blocking_results"][0]
        self.assertEqual(expected, record["policy_violation"])

    def test_thresholds_and_severities(self):
        """Only medium, high and critical findings violate these policies."""
        with tempfile.TemporaryDirectory() as workspace:
            root = Path(workspace)
            gate, policies = policy_engine.load_policy()
            self.assertEqual("enforce", gate["mode"])
            for tool in ("semgrep", "pylint"):
                policy = policies[tool]
                self.assertTrue(policy["blocking"])
                self.assertEqual("medium_and_above", policy["fail_on"]["severity"])
                for severity in (None, "info", "low", "medium", "high", "critical"):
                    with self.subTest(tool=tool, severity=severity):
                        result = {"tool": tool, "executed": True, "max_severity": severity,
                                  "violation_count": int(severity is not None)}
                        self.check_decision(
                            root, result, severity in ("medium", "high", "critical")
                        )
                for status in (
                    {"executed": False}, {"executed": True, "runtime_error": True}
                ):
                    self.check_decision(root, {"tool": tool, **status}, True)

    def test_semgrep_native_findings(self):
        """Semgrep warnings and errors block; info and inventory do not."""
        with tempfile.TemporaryDirectory() as workspace:
            root = Path(workspace)
            for native, expected in (("WARNING", True), ("ERROR", True),
                                     ("INFO", False), ("INVENTORY", False)):
                with self.subTest(native=native):
                    artifact = {"results": [{"check_id": "synthetic-test", "path": "sample.java",
                                             "start": {"line": 1, "col": 1},
                                             "extra": {
                                                       "severity": native,
                                                       "message": "Synthetic fixture"}}]}
                    (root / "semgrep.json").write_text(
                        json.dumps(artifact), encoding="utf-8"
                    )
                    result = semgrep.parse_semgrep(root)
                    self.assertFalse(result["runtime_error"])
                    self.assertTrue(result["executed"])
                    self.assertEqual(1, result["violation_count"])
                    self.check_decision(root, result, expected)

    def test_pylint_native_findings(self):
        """Pylint warnings, errors and fatal findings block; style findings do not."""
        with tempfile.TemporaryDirectory() as workspace:
            root = Path(workspace)
            for native, expected in (("warning", True), ("error", True), ("fatal", True),
                                     ("convention", False), ("refactor", False)):
                with self.subTest(native=native):
                    artifact = [{"type": native, "path": "sample.py", "line": 1,
                                 "column": 0, "symbol": "synthetic-test",
                                 "message": "Synthetic fixture"}]
                    (root / "pylint.json").write_text(
                        json.dumps(artifact), encoding="utf-8"
                    )
                    result = pylint.parse_pylint(root)
                    self.assertFalse(result["runtime_error"])
                    self.assertTrue(result["executed"])
                    self.assertEqual(1, result["violation_count"])
                    self.check_decision(root, result, expected)


if __name__ == "__main__":
    unittest.main()
