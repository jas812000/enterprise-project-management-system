"""Regression coverage for Stylelint explicit JSON reports."""
import json
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import Mock, patch

from quality.Local_Scans.checks import check_stylelint
from quality.CI.gate.parsers.stylelint import parse_stylelint


class StylelintOutputTests(unittest.TestCase):
    """Verify explicit reports and rejected missing/invalid artifacts."""

    def test_report_file_and_failure_contract(self):
        """A report may be valid even when stdout is empty."""
        cases = (
            (0, [{"warnings": []}], "completed", 0),
            (2, [{"warnings": [{"rule": "color-no-invalid-hex",
                                "severity": "error"}]}], "completed", 1),
            (2, None, "failed", 0),
            (2, [{"warnings": [], "invalidOptionWarnings": ["bad"]}], "failed", 0),
            (0, [], "failed", 0),
            (1, [{"warnings": []}], "failed", 0),
        )
        for code, payload, status, count in cases:
            with self.subTest(code=code, status=status, payload=payload):
                self.verify_case(code, payload, status, count)

    def verify_case(self, code, payload, status, count):
        """Exercise one report outcome with an isolated mocked scanner."""
        with TemporaryDirectory() as directory:
            root = Path(directory)
            repo, raw, tools = (root / name for name in ("repo", "raw", "tools"))
            repo.mkdir()
            (repo / "main.css").write_text("a { color: red; }", encoding="utf-8")
            executable = tools / "stylelint/node_modules/.bin/stylelint"
            executable.parent.mkdir(parents=True)
            executable.touch()

            def execute(command, **kwargs):
                self.assertIn("--output-file", command)
                self.assertIsNotNone(kwargs["stderr"])
                if payload is not None:
                    output = Path(command[command.index("--output-file") + 1])
                    output.write_text(json.dumps(payload), encoding="utf-8")
                return Mock(returncode=code)

            with patch("quality.Local_Scans.checks.scanner_runner.subprocess.run",
                       side_effect=execute):
                check_stylelint.run(repo, raw, tools)
            result = json.loads((raw / "stylelint.status.json").read_text(encoding="utf-8"))
            self.assertEqual(result["status"], status)
            self.assertEqual((raw / "stylelint.json").exists(), status == "completed")
            if status == "completed":
                self.assertEqual(parse_stylelint(raw)["violation_count"], count)


if __name__ == "__main__":
    unittest.main()
