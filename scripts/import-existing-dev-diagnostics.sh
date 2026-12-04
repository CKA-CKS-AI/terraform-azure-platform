#!/usr/bin/env bash
set -euo pipefail

if [[ -z "${ARM_SUBSCRIPTION_ID:-}" ]]; then
  echo "ARM_SUBSCRIPTION_ID must identify the subscription containing the dev resources." >&2
  exit 2
fi

if ! command -v az >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1; then
  echo "Azure CLI and Python 3 are required to inspect existing diagnostic settings." >&2
  exit 1
fi

if ! current_subscription="$(az account show --query id --output tsv)"; then
  echo "Azure CLI must be authenticated before importing diagnostic settings." >&2
  exit 1
fi
if [[ "$current_subscription" != "$ARM_SUBSCRIPTION_ID" ]]; then
  echo "Azure CLI subscription '$current_subscription' does not match ARM_SUBSCRIPTION_ID '$ARM_SUBSCRIPTION_ID'." >&2
  exit 1
fi

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
INFRA_DIR="$REPO_ROOT/infrastructure"
LOCATION="${TF_VAR_location:-eastus}"
RESOURCE_GROUP="rg-opella-dev-${LOCATION,,}-001"

if [[ ! -f "$REPO_ROOT/environments/dev/terraform.tfvars" ]]; then
  echo "Dev environment variables were not found." >&2
  exit 1
fi

cd "$INFRA_DIR"

import_if_existing() {
  local address="$1"
  local target_resource_id="$2"
  local setting_name="$3"
  local current_state
  local resource_result
  local settings_json
  local setting_exists

  if ! current_state="$(terraform state list -no-color)"; then
    echo "Could not read Terraform state; refusing to import diagnostic settings." >&2
    return 1
  fi

  if grep -Fqx -- "$address" <<<"$current_state"; then
    echo "Already tracked in state: $address"
    return 0
  fi

  if ! resource_result="$(az resource show \
    --ids "$target_resource_id" \
    --only-show-errors \
    --output json 2>&1)"; then
    if grep -Eq 'ResourceNotFound|ResourceGroupNotFound|404' <<<"$resource_result"; then
      echo "Target resource is not provisioned yet; no import needed: $target_resource_id"
      return 0
    fi
    printf 'Could not verify target resource %s:\n%s\n' "$target_resource_id" "$resource_result" >&2
    return 1
  fi

  if ! settings_json="$(az monitor diagnostic-settings list \
    --resource "$target_resource_id" \
    --only-show-errors \
    --output json 2>&1)"; then
    printf 'Could not list diagnostic settings for %s:\n%s\n' "$target_resource_id" "$settings_json" >&2
    return 1
  fi

  if ! setting_exists="$(python3 -c \
    'import json,sys; print(str(any(item.get("name") == sys.argv[1] for item in json.load(sys.stdin))).lower())' \
    "$setting_name" <<<"$settings_json")"; then
    echo "Azure CLI returned invalid diagnostic-settings JSON for '$target_resource_id'." >&2
    return 1
  fi
  if [[ "$setting_exists" != "true" ]]; then
    echo "No existing diagnostic setting to import: $setting_name"
    return 0
  fi

  echo "Importing existing diagnostic setting: $address"
  terraform import -input=false \
    -var-file=../environments/dev/terraform.tfvars \
    "$address" \
    "$target_resource_id|$setting_name"
}

import_if_existing \
  'module.monitoring.azurerm_monitor_diagnostic_setting.this["compute"]' \
  "/subscriptions/$ARM_SUBSCRIPTION_ID/resourceGroups/$RESOURCE_GROUP/providers/Microsoft.Compute/virtualMachines/vm-opella-dev-eastus-001" \
  "opella-dev-compute-diagnostics"

import_if_existing \
  'module.monitoring.azurerm_monitor_diagnostic_setting.this["keyvault"]' \
  "/subscriptions/$ARM_SUBSCRIPTION_ID/resourceGroups/$RESOURCE_GROUP/providers/Microsoft.KeyVault/vaults/kvopelladevdev002" \
  "opella-dev-keyvault-diagnostics"

import_if_existing \
  'module.monitoring.azurerm_monitor_diagnostic_setting.this["storage"]' \
  "/subscriptions/$ARM_SUBSCRIPTION_ID/resourceGroups/$RESOURCE_GROUP/providers/Microsoft.Storage/storageAccounts/opelladevdev002" \
  "opella-dev-storage-diagnostics"

import_if_existing \
  'azurerm_monitor_diagnostic_setting.storage_blob_read' \
  "/subscriptions/$ARM_SUBSCRIPTION_ID/resourceGroups/$RESOURCE_GROUP/providers/Microsoft.Storage/storageAccounts/opelladevdev002/blobServices/default" \
  "opella-dev-storage-blob-read"
