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
if [[ ! -f "$REPO_ROOT/environments/dev/terraform.tfvars" ]]; then
  echo "Dev environment variables were not found." >&2
  exit 1
fi

cd "$INFRA_DIR"

if ! config_json="$(printf '%s\n' \
  'jsonencode({ environment = var.environment, location = var.location, suffix = var.storage_account_suffix })' |
  terraform console -no-color -var-file=../environments/dev/terraform.tfvars)"; then
  echo "Could not resolve dev resource names from the Terraform configuration." >&2
  exit 1
fi
if ! config_lines="$(python3 -c '
import json, sys
config = json.loads(json.loads(sys.stdin.read()))
if config["environment"] != "dev":
    raise ValueError("The diagnostic importer only supports the dev environment")
values = []
for key in ("environment", "location", "suffix"):
    value = config[key]
    if not isinstance(value, str) or not value or "\n" in value or "\r" in value:
        raise ValueError("Invalid Terraform value: " + key)
    values.append(value)
sys.stdout.buffer.write(("\n".join(values) + "\n").encode())
' <<<"$config_json")"; then
  echo "Could not parse dev resource names from Terraform console output." >&2
  exit 1
fi
mapfile -t config <<<"$config_lines"
ENVIRONMENT="${config[0]}"
LOCATION="${config[1]}"
SUFFIX="${config[2]}"
RESOURCE_GROUP="rg-opella-${ENVIRONMENT}-${LOCATION}-001"
NAME_PREFIX="opella-${ENVIRONMENT}"
STORAGE_ACCOUNT="opella${ENVIRONMENT}${SUFFIX}"
KEY_VAULT="kvopella${ENVIRONMENT}${SUFFIX}"
VM_NAME="vm-opella-${ENVIRONMENT}-${LOCATION}-001"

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
    'import json,sys; sys.stdout.buffer.write(str(any(item.get("name") == sys.argv[1] for item in json.load(sys.stdin))).lower().encode())' \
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
  "/subscriptions/$ARM_SUBSCRIPTION_ID/resourceGroups/$RESOURCE_GROUP/providers/Microsoft.Compute/virtualMachines/$VM_NAME" \
  "$NAME_PREFIX-compute-diagnostics"

import_if_existing \
  'module.monitoring.azurerm_monitor_diagnostic_setting.this["keyvault"]' \
  "/subscriptions/$ARM_SUBSCRIPTION_ID/resourceGroups/$RESOURCE_GROUP/providers/Microsoft.KeyVault/vaults/$KEY_VAULT" \
  "$NAME_PREFIX-keyvault-diagnostics"

import_if_existing \
  'module.monitoring.azurerm_monitor_diagnostic_setting.this["storage"]' \
  "/subscriptions/$ARM_SUBSCRIPTION_ID/resourceGroups/$RESOURCE_GROUP/providers/Microsoft.Storage/storageAccounts/$STORAGE_ACCOUNT" \
  "$NAME_PREFIX-storage-diagnostics"

import_if_existing \
  'azurerm_monitor_diagnostic_setting.storage_blob_read' \
  "/subscriptions/$ARM_SUBSCRIPTION_ID/resourceGroups/$RESOURCE_GROUP/providers/Microsoft.Storage/storageAccounts/$STORAGE_ACCOUNT/blobServices/default" \
  "$NAME_PREFIX-storage-blob-read"
