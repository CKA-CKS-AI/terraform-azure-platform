#!/usr/bin/env bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
script="$root/scripts/bootstrap-state-backend.sh"
tmp="$(mktemp -d)"
trap 'rm -f "$tmp/az" "$tmp/calls"; rmdir "$tmp"' EXIT

if output="$(TERRAFORM_PRINCIPAL_ID= bash "$script" 2>&1)"; then
  echo "Bootstrap must reject a missing pipeline principal." >&2
  exit 1
fi
grep -Fq 'Missing required argument: --terraform-client-id or --terraform-principal-id' <<<"$output"

if output="$(TERRAFORM_PRINCIPAL_ID= bash "$script" --terraform-principal-id invalid 2>&1)"; then
  echo "Bootstrap must reject an invalid principal ID." >&2
  exit 1
fi
grep -Fq 'must be in UUID format' <<<"$output"

if output="$(TERRAFORM_PRINCIPAL_ID= bash "$script" --local-only --terraform-principal-id 00000000-0000-0000-0000-000000000001 2>&1)"; then
  echo "Bootstrap must reject contradictory access options." >&2
  exit 1
fi
grep -Fq 'Use only one of --local-only, --terraform-client-id, or --terraform-principal-id' <<<"$output"

cat >"$tmp/az" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$TEST_AZ_CALLS"
case "$1 $2 $3" in
  "storage account show")
    if [[ " $* " == *" --query id "* ]]; then echo "/subscriptions/test/resourceGroups/state/providers/Microsoft.Storage/storageAccounts/state"; fi
    ;;
  "ad signed-in-user show") echo "00000000-0000-0000-0000-000000000002" ;;
  "ad sp show")
    if [[ "${LOOKUP_FAIL:-false}" == "true" ]]; then exit 1; fi
    echo "00000000-0000-0000-0000-000000000001"
    ;;
  "role assignment list") echo "${EXISTING_ROLES:-0}" ;;
esac
EOF
chmod +x "$tmp/az"
export PATH="$tmp:$PATH"
export TEST_AZ_CALLS="$tmp/calls"
export ALLOWED_IP="198.51.100.1"

TERRAFORM_PRINCIPAL_ID= bash "$script" --terraform-principal-id 00000000-0000-0000-0000-000000000001 --skip-lock >/dev/null
grep -q 'role assignment create .*--assignee-object-id 00000000-0000-0000-0000-000000000001 .*--role Storage Blob Data Contributor' "$TEST_AZ_CALLS"
grep -q 'role assignment create .*--assignee-object-id 00000000-0000-0000-0000-000000000002 .*--role Storage Blob Data Contributor' "$TEST_AZ_CALLS"
grep -q 'storage account update .*--default-action Deny --public-network-access Enabled' "$TEST_AZ_CALLS"

: >"$TEST_AZ_CALLS"
TERRAFORM_PRINCIPAL_ID= bash "$script" --terraform-client-id 00000000-0000-0000-0000-000000000003 --skip-lock >/dev/null
grep -q 'ad sp show --id 00000000-0000-0000-0000-000000000003' "$TEST_AZ_CALLS"
grep -q 'role assignment create .*--assignee-object-id 00000000-0000-0000-0000-000000000001 .*--assignee-principal-type ServicePrincipal' "$TEST_AZ_CALLS"

: >"$TEST_AZ_CALLS"
TERRAFORM_PRINCIPAL_ID= EXISTING_ROLES=1 bash "$script" --terraform-client-id 00000000-0000-0000-0000-000000000003 --skip-lock >/dev/null
if grep -q 'role assignment create ' "$TEST_AZ_CALLS"; then
  echo "Existing backend role assignments must not be recreated." >&2
  exit 1
fi

: >"$TEST_AZ_CALLS"
if output="$(TERRAFORM_PRINCIPAL_ID= LOOKUP_FAIL=true bash "$script" --terraform-client-id 00000000-0000-0000-0000-000000000003 --skip-lock 2>&1)"; then
  echo "Bootstrap must reject an unresolved service principal." >&2
  exit 1
fi
grep -Fq 'Could not resolve the GitHub deployment service principal' <<<"$output"
if grep -q 'group create' "$TEST_AZ_CALLS"; then
  echo "Identity lookup must succeed before creating resources." >&2
  exit 1
fi

if output="$(TERRAFORM_PRINCIPAL_ID= bash "$script" --terraform-principal-id 00000000-0000-0000-0000-000000000003 --skip-lock 2>&1)"; then
  echo "Bootstrap must reject a client ID passed as an object ID." >&2
  exit 1
fi
grep -Fq 'must be the service principal object ID' <<<"$output"

: >"$TEST_AZ_CALLS"
TERRAFORM_PRINCIPAL_ID= bash "$script" --local-only --skip-lock >/dev/null
[[ "$(grep -c 'role assignment create ' "$TEST_AZ_CALLS")" -eq 1 ]]
grep -q 'role assignment create .*--assignee-object-id 00000000-0000-0000-0000-000000000002 ' "$TEST_AZ_CALLS"

echo "Backend bootstrap validation tests passed."
