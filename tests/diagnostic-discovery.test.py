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


class BootstrapStageTests(unittest.TestCase):
    def run_stage(self, stage, changes):
        workflow = (ROOT / ".github" / "workflows" / "terraform-bootstrap-stage.yml").read_text(encoding="utf-8")
        step = workflow.split("      - name: Plan bootstrap stage\n", 1)[1]
        script = step.split("        run: |\n", 1)[1].split("\n      - uses:", 1)[0]
        jq = os.environ.get("TEST_JQ") or shutil.which("jq")
        if not jq:
            self.fail("jq is required to run bootstrap stage tests")
        with tempfile.TemporaryDirectory() as directory:
            plan = Path(directory) / "plan.json"
            plan.write_text(json.dumps({"resource_changes": changes}), encoding="utf-8")
            output = Path(directory) / "output"
            output.touch()
            env = dict(os.environ, STAGE=stage, ENVIRONMENT="dev", RUNNER_TEMP=directory,
                       GITHUB_OUTPUT=str(output), MOCK_PLAN=str(plan), JQ_PATH=jq)
            mocks = r"""
terraform() {
  if [[ "$1 $2" == "show -json" ]]; then cat "$MOCK_PLAN"
  elif [[ "$1" == "show" ]]; then echo "reviewable plan"
  fi
}
jq() { "$JQ_PATH" "$@"; }
"""
            result = subprocess.run(
                [os.environ.get("TEST_BASH", "bash"), "-c", mocks + textwrap.dedent(script)],
                env=env, cwd=directory, capture_output=True, text=True, check=False,
            )
            return result, output.read_text(encoding="utf-8")

    def test_only_missing_parent_triggers_prerequisite_apply(self):
        parent = {"address": "module.storage.azurerm_storage_account.this", "change": {"actions": ["create"]}}
        result, output = self.run_stage("prerequisites", [parent])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(output.strip(), "required=true")
        parent["change"]["actions"] = ["update"]
        result, output = self.run_stage("prerequisites", [parent])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(output.strip(), "required=false")

    def test_preparation_fails_on_unrelated_changes_or_deletion(self):
        parent = {"address": "module.compute.azurerm_linux_virtual_machine.this", "change": {"actions": ["create"]}}
        unrelated = {"address": "module.storage.example", "change": {"actions": ["update"]}}
        result, output = self.run_stage("prerequisites", [parent, unrelated])
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(output, "")
        parent["change"]["actions"] = ["delete", "create"]
        result, output = self.run_stage("prerequisites", [parent])
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(output, "")
        group = {"address": "azurerm_resource_group.this", "change": {"actions": ["delete", "create"]}}
        result, output = self.run_stage("group", [group])
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(output, "")

    def test_group_creation_is_reviewed(self):
        group = {"address": "azurerm_resource_group.this", "change": {"actions": ["create"]}}
        result, output = self.run_stage("group", [group])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(output.strip(), "required=true")


class ReplacementStateTests(unittest.TestCase):
    def run_guard(self, state):
        workflow = WORKFLOW.read_text(encoding="utf-8")
        step = workflow.split("      - name: Confirm existing workload state\n", 1)[1]
        script = step.split("        run: |\n", 1)[1].split("\n      - name:", 1)[0]
        jq = os.environ.get("TEST_JQ") or shutil.which("jq")
        if not jq:
            self.fail("jq is required to test the replacement state guard")
        mocks = 'terraform() { printf "%s\\n" "$MOCK_STATE"; }\njq() { "$JQ_PATH" "$@"; }\n'
        return subprocess.run(
            [os.environ.get("TEST_BASH", "bash"), "-c", mocks + textwrap.dedent(script)],
            env=dict(os.environ, MOCK_STATE=json.dumps(state), JQ_PATH=jq),
            capture_output=True, text=True, check=False,
        )

    def test_requires_existing_resource_group_in_state(self):
        state = {"values": {"root_module": {"resources": [
            {"address": "azurerm_resource_group.this", "values": {"name": "rg-existing"}}
        ]}}}
        self.assertEqual(self.run_guard(state).returncode, 0)
        for empty_state in ({}, {"values": {"root_module": {"resources": []}}}):
            with self.subTest(state=empty_state):
                result = self.run_guard(empty_state)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Existing workload state is missing", result.stderr)


if __name__ == "__main__":
    unittest.main()
