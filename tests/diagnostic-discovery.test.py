import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import textwrap
import unittest


ROOT = Path(__file__).resolve().parents[1]
WORKFLOW = ROOT / ".github" / "workflows" / "terraform-deploy.yml"
IDS = {
    "compute": "vm|compute-setting",
    "keyvault": "vault|keyvault-setting",
    "storage": "account|storage-setting",
    "storage_blob_read": "blob|blob-setting",
}

MOCKS = r"""
terraform() {
  if [[ "$MOCK_CASE" == "locked" ]] || [[ "$MOCK_CASE" == "locked_once" && ! -e "$MOCK_ATTEMPT" ]]; then
    touch "$MOCK_ATTEMPT"
    echo 'Error acquiring the state lock' >&2
    return 1
  fi
  printf 'Acquiring state lock.\n%s\nReleasing state lock.\n' "$MOCK_CONSOLE"
}
jq() { "$JQ_PATH" "$@"; }
sleep() { :; }
az() {
  resource="$5"
  case "$MOCK_CASE" in
    forbidden) echo 'ERROR: (AuthorizationFailed) Denied' >&2; return 1 ;;
    malformed) echo '{}'; return 0 ;;
    missing) echo 'ERROR: (ResourceNotFound) Absent' >&2; return 3 ;;
    missing_group) echo 'ERROR: (ResourceGroupNotFound) Absent' >&2; return 3 ;;
    partial) if [[ "$resource" != "vm" ]]; then echo '[]'; return 0; fi ;;
  esac
  case "$resource" in
    vm) echo '["compute-setting"]' ;;
    vault) echo '["keyvault-setting"]' ;;
    account) echo '["storage-setting"]' ;;
    blob) echo '["blob-setting"]' ;;
    *) return 2 ;;
  esac
}
"""


class DiscoveryTests(unittest.TestCase):
    def run_discovery(self, case, console=None):
        workflow = WORKFLOW.read_text(encoding="utf-8")
        step = workflow.split("      - name: Discover existing diagnostics for Terraform import\n", 1)[1]
        script = step.split("        run: |\n", 1)[1].split("\n      - name:", 1)[0]
        jq = os.environ.get("TEST_JQ") or shutil.which("jq")
        if not jq:
            self.fail("jq is required to run diagnostic discovery tests")
        with tempfile.TemporaryDirectory() as directory:
            github_env = Path(directory) / "github-env"
            github_env.touch()
            env = dict(
                os.environ,
                JQ_PATH=jq,
                GITHUB_ENV=str(github_env),
                ENVIRONMENT="dev",
                MOCK_CASE=case,
                MOCK_ATTEMPT=str(Path(directory) / "attempt"),
                MOCK_CONSOLE=json.dumps(json.dumps(IDS)) if console is None else console,
            )
            result = subprocess.run(
                [os.environ.get("TEST_BASH", "bash"), "-c", MOCKS + textwrap.dedent(script)],
                env=env,
                capture_output=True,
                text=True,
                check=False,
            )
            return result, github_env.read_text(encoding="utf-8")

    def test_existing_absent_and_partial_diagnostics(self):
        for case, expected in (("all", list(IDS)), ("missing", []), ("missing_group", []), ("partial", ["compute"])):
            with self.subTest(case=case):
                result, output = self.run_discovery(case)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(json.loads(output.strip().split("=", 1)[1]), expected)

    def test_discovery_errors_fail_closed(self):
        for case, console in (("forbidden", None), ("malformed", None), ("locked", None), ("all", "(sensitive value)")):
            with self.subTest(case=case, console=console):
                result, output = self.run_discovery(case, console)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(output, "")

    def test_discovery_retries_a_temporary_lock(self):
        result, output = self.run_discovery("locked_once")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("state is locked; retrying", result.stdout)
        self.assertEqual(json.loads(output.strip().split("=", 1)[1]), list(IDS))


if __name__ == "__main__":
    unittest.main()
