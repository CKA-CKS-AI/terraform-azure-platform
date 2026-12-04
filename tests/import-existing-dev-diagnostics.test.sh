#!/usr/bin/env bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -f "$tmp/az" "$tmp/terraform" "$tmp/python3" "$tmp/calls"; rmdir "$tmp"' EXIT
export TEST_CALLS="$tmp/calls"
export TEST_PYTHON="${TEST_PYTHON:-$(command -v python)}"
export ARM_SUBSCRIPTION_ID="test-subscription"
export PATH="$tmp:$PATH"

cat >"$tmp/python3" <<'EOF'
#!/usr/bin/env bash
exec "$TEST_PYTHON" "$@"
EOF
cat >"$tmp/az" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  "account show") echo "$ARM_SUBSCRIPTION_ID" ;;
  "resource show") echo '{}' ;;
  "monitor diagnostic-settings")
    if [[ "${FAIL_DIAGNOSTICS:-false}" == "true" ]]; then exit 1; fi
    echo '[{"name":"opella-dev-compute-diagnostics"},{"name":"opella-dev-keyvault-diagnostics"},{"name":"opella-dev-storage-diagnostics"},{"name":"opella-dev-storage-blob-read"}]'
    ;;
  *) echo "Unexpected az command: $*" >&2; exit 1 ;;
esac
EOF
cat >"$tmp/terraform" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  console)
    cat >/dev/null
    echo '"{\"environment\":\"dev\",\"location\":\"westus2\",\"suffix\":\"dev003\"}"'
    ;;
  state)
    if [[ "${ALREADY_TRACKED:-false}" == "true" ]]; then
      printf '%s\n' \
        'module.monitoring.azurerm_monitor_diagnostic_setting.this["compute"]' \
        'module.monitoring.azurerm_monitor_diagnostic_setting.this["keyvault"]' \
        'module.monitoring.azurerm_monitor_diagnostic_setting.this["storage"]' \
        'azurerm_monitor_diagnostic_setting.storage_blob_read'
    fi
    ;;
  import) printf '%s\n' "$*" >>"$TEST_CALLS" ;;
  *) echo "Unexpected Terraform command: $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$tmp/az" "$tmp/terraform" "$tmp/python3"

bash "$root/scripts/import-existing-dev-diagnostics.sh"
[[ "$(wc -l <"$TEST_CALLS")" -eq 4 ]]
grep -Fq 'rg-opella-dev-westus2-001/providers/Microsoft.Compute/virtualMachines/vm-opella-dev-westus2-001|opella-dev-compute-diagnostics' "$TEST_CALLS"
grep -Fq 'vaults/kvopelladevdev003|opella-dev-keyvault-diagnostics' "$TEST_CALLS"
grep -Fq 'storageAccounts/opelladevdev003|opella-dev-storage-diagnostics' "$TEST_CALLS"
grep -Fq 'storageAccounts/opelladevdev003/blobServices/default|opella-dev-storage-blob-read' "$TEST_CALLS"

: >"$TEST_CALLS"
ALREADY_TRACKED=true bash "$root/scripts/import-existing-dev-diagnostics.sh"
[[ ! -s "$TEST_CALLS" ]]

if FAIL_DIAGNOSTICS=true bash "$root/scripts/import-existing-dev-diagnostics.sh"; then
  echo "Diagnostic lookup failure must fail the importer." >&2
  exit 1
fi

echo "Diagnostic import tests passed."
