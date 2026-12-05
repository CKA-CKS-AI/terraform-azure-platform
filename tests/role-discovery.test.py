import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import textwrap
import unittest


ROOT = Path(__file__).resolve().parents[1]
WORKFLOW = ROOT / ".github" / "workflows" / "terraform-rbac.yml"
SUBSCRIPTION = "00000000-0000-0000-0000-000000000001"
PRINCIPAL = "00000000-0000-0000-0000-000000000002"
GROUP = "rg-opella-dev-eastus-001"
SCOPE = f"/subscriptions/{SUBSCRIPTION}/resourceGroups/{GROUP}"
ROLES = {
    "contributor": "b24988ac-6180-42a0-ab88-20f7382dd24c",
    "rbac_administrator": "f58310d9-a9f6-439a-9e8d-f62e7b41a168",
    "locks_contributor": "28bf596f-4eb7-45ce-b5bc-6cf482fec137",
}

MOCKS = r"""
jq() { "$JQ_PATH" "$@"; }
az() {
  if [[ "$MOCK_FAILURE" == "true" ]]; then echo "Authorization failed" >&2; return 1; fi
  printf '%s\n' "$MOCK_ASSIGNMENTS"
}
"""


def assignment(role, identifier, scope=SCOPE, principal=PRINCIPAL):
    return {
        "id": f"{scope}/providers/Microsoft.Authorization/roleAssignments/{identifier}",
        "scope": scope,
        "principalId": principal,
        "roleDefinitionId": f"/subscriptions/{SUBSCRIPTION}/providers/Microsoft.Authorization/roleDefinitions/{ROLES[role]}",
    }


class RoleDiscoveryTests(unittest.TestCase):
    def run_discovery(self, assignments, failure=False):
        workflow = WORKFLOW.read_text(encoding="utf-8")
        step = workflow.split("      - name: Discover existing workload role assignments\n", 1)[1]
        script = step.split("        run: |\n", 1)[1].split("\n      - name:", 1)[0]
        jq = os.environ.get("TEST_JQ") or shutil.which("jq")
        if not jq:
            self.fail("jq is required to run role discovery tests")
        with tempfile.TemporaryDirectory() as directory:
            github_env = Path(directory) / "github-env"
            github_env.touch()
            env = dict(
                os.environ,
                JQ_PATH=jq,
                GITHUB_ENV=str(github_env),
                ARM_SUBSCRIPTION_ID=SUBSCRIPTION,
                TF_VAR_resource_group_name=GROUP,
                TF_VAR_principal_id=PRINCIPAL,
                MSYS_NO_PATHCONV="1",
                MOCK_ASSIGNMENTS=json.dumps(assignments),
                MOCK_FAILURE=str(failure).lower(),
            )
            result = subprocess.run(
                [os.environ.get("TEST_BASH", "bash"), "-c", MOCKS + textwrap.dedent(script)],
                env=env,
                capture_output=True,
                text=True,
                check=False,
            )
            return result, github_env.read_text(encoding="utf-8")

    def test_scoped_assignments_are_selected(self):
        contributor = assignment("contributor", "00000000-0000-0000-0000-000000000014")
        admin = assignment("rbac_administrator", "00000000-0000-0000-0000-000000000010")
        locks = assignment("locks_contributor", "00000000-0000-0000-0000-000000000011")
        inherited = assignment("locks_contributor", "00000000-0000-0000-0000-000000000012", scope=f"/subscriptions/{SUBSCRIPTION}")
        other_principal = assignment("locks_contributor", "00000000-0000-0000-0000-000000000013", principal="someone-else")
        result, output = self.run_discovery([admin, locks, contributor, inherited, other_principal])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(output.strip().split("=", 1)[1]), {
            "contributor": contributor["id"], "rbac_administrator": admin["id"], "locks_contributor": locks["id"]
        })

    def test_no_assignments_produces_empty_map(self):
        result, output = self.run_discovery([])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(output.strip().split("=", 1)[1]), {})

    def test_ambiguous_malformed_and_unauthorized_fail(self):
        admin = assignment("rbac_administrator", "00000000-0000-0000-0000-000000000010")
        duplicate = assignment("rbac_administrator", "00000000-0000-0000-0000-000000000011")
        for assignments, failure in (([admin, duplicate], False), ([{}], False), ([], True)):
            with self.subTest(assignments=assignments, failure=failure):
                result, output = self.run_discovery(assignments, failure)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(output, "")


if __name__ == "__main__":
    unittest.main()
