#!/usr/bin/env bash
set -euo pipefail

if [[ -z "${ARM_SUBSCRIPTION_ID:-}" ]]; then
  echo "ARM_SUBSCRIPTION_ID must identify the subscription containing the dev resources." >&2
  exit 2
fi

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
INFRA_DIR="$REPO_ROOT/infrastructure"
RESOURCE_GROUP="rg-opella-dev-eastus-001"

if [[ ! -f "$REPO_ROOT/environments/dev/terraform.tfvars" ]]; then
  echo "Dev environment variables were not found." >&2
  exit 1
fi

cd "$INFRA_DIR"

import_if_missing() {
  local address="$1"
  local resource_id="$2"
  local current_state

  if ! current_state="$(terraform state list -no-color)"; then
    echo "Could not read Terraform state; refusing to import diagnostic settings." >&2
    return 1
  fi

  if grep -Fqx -- "$address" <<<"$current_state"; then
    echo "Already tracked in state: $address"
    return 0
  fi

  echo "Importing existing diagnostic setting: $address"
  terraform import -input=false \
    -var-file=../environments/dev/terraform.tfvars \
    "$address" \
    "$resource_id"
}

import_if_missing \
  'module.monitoring.azurerm_monitor_diagnostic_setting.this["compute"]' \
  "/subscriptions/$ARM_SUBSCRIPTION_ID/resourceGroups/$RESOURCE_GROUP/providers/Microsoft.Compute/virtualMachines/vm-opella-dev-eastus-001|opella-dev-compute-diagnostics"

import_if_missing \
  'module.monitoring.azurerm_monitor_diagnostic_setting.this["keyvault"]' \
  "/subscriptions/$ARM_SUBSCRIPTION_ID/resourceGroups/$RESOURCE_GROUP/providers/Microsoft.KeyVault/vaults/kvopelladevdev002|opella-dev-keyvault-diagnostics"

import_if_missing \
  'module.monitoring.azurerm_monitor_diagnostic_setting.this["storage"]' \
  "/subscriptions/$ARM_SUBSCRIPTION_ID/resourceGroups/$RESOURCE_GROUP/providers/Microsoft.Storage/storageAccounts/opelladevdev002|opella-dev-storage-diagnostics"
