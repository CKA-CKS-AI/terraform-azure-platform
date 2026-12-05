#!/usr/bin/env bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -f "$tmp/az" "$tmp/curl" "$tmp/python3" "$tmp/timeout" "$tmp/sleep" "$tmp/calls" "$tmp/az-calls" "$tmp/terraform-backend-network-1-1.state"; rmdir "$tmp"' EXIT
export PATH="$tmp:$PATH"
export TEST_PYTHON="${TEST_PYTHON:-$(command -v python)}"
export TEST_CALLS="$tmp/calls"
export TEST_AZ_CALLS="$tmp/az-calls"
export AZURE_BACKEND_RG="state-rg"
export AZURE_BACKEND_STORAGE="stateaccount"
export AZURE_BACKEND_CONTAINER="state"
export RUNNER_TEMP="$tmp"
export GITHUB_RUN_ID=1
export GITHUB_RUN_ATTEMPT=1

cat >"$tmp/python3" <<'EOF'
#!/usr/bin/env bash
exec "$TEST_PYTHON" "$@"
EOF
cat >"$tmp/curl" <<'EOF'
#!/usr/bin/env bash
echo 198.51.100.1
EOF
cat >"$tmp/sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat >"$tmp/az" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$TEST_AZ_CALLS"
if [[ "$1 $2 $3" == "storage account show" ]]; then
  if [[ " $* " == *" publicNetworkAccess "* ]]; then echo Enabled; else echo Deny; fi
elif [[ "$1 $2 $3" == "storage account network-rule" && "$4" == "list" ]]; then
  echo '[]'
fi
EOF
cat >"$tmp/timeout" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$TEST_CALLS"
if [[ "${PROBE_TIMEOUT:-false}" == "true" ]]; then exit 124; fi
if [[ "${PROBE_DENIED:-false}" == "true" ]]; then
  echo "Authorization denied" >&2
  exit 1
fi
exit 0
EOF
chmod +x "$tmp/az" "$tmp/curl" "$tmp/python3" "$tmp/timeout" "$tmp/sleep"

bash "$root/scripts/open-backend-network.sh"
[[ "$(wc -l <"$TEST_CALLS")" -eq 1 ]]
grep -Fq '15s az storage blob list' "$TEST_CALLS"

rm -f "$RUNNER_TEMP/terraform-backend-network-1-1.state"
: >"$TEST_AZ_CALLS"
AZURE_BACKEND_NETWORK_MODE=demo-open bash "$root/scripts/open-backend-network.sh"
grep -q 'storage account update .*--default-action Allow' "$TEST_AZ_CALLS"
if grep -q 'network-rule add' "$TEST_AZ_CALLS"; then
  echo "Demo mode must not add a runner IP rule." >&2
  exit 1
fi
bash "$root/scripts/close-backend-network.sh"
grep -q 'storage account update .*--default-action Deny' "$TEST_AZ_CALLS"

: >"$TEST_CALLS"
if output="$(PROBE_TIMEOUT=true bash "$root/scripts/open-backend-network.sh" 2>&1)"; then
  echo "Timed-out probes must fail." >&2
  exit 1
fi
[[ "$(wc -l <"$TEST_CALLS")" -eq 15 ]]
grep -Fq 'final Azure Storage probe timed out' <<<"$output"

rm -f "$RUNNER_TEMP/terraform-backend-network-1-1.state"
if output="$(PROBE_DENIED=true bash "$root/scripts/open-backend-network.sh" 2>&1)"; then
  echo "Denied probes must fail." >&2
  exit 1
fi
grep -Fq 'Authorization denied' <<<"$output"
grep -Fq "Storage Blob Data Contributor assignment" <<<"$output"

echo "Backend network probe tests passed."
