#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Delete the Azure Storage account used by the local Terraform state backend.

WARNING: This permanently deletes the storage account, its Terraform state, and
the resource group. The resource group is deleted only when it contains no other
resources.

Usage:
  ./scripts/remove-state-backend.sh \
    [--subscription-id 47ec0b7d-108b-4f6e-bf10-2f3334ccf901] \
    [--resource-group stateresourcegroup] \
    [--storage-account devoplstate2026]

With no options, the script targets the defaults shown above and does not prompt.
EOF
}

SUBSCRIPTION_ID="47ec0b7d-108b-4f6e-bf10-2f3334ccf901"
RESOURCE_GROUP="stateresourcegroup"
STORAGE_ACCOUNT="devoplstate2026"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --subscription-id) SUBSCRIPTION_ID="${2:-}"; shift 2 ;;
    --resource-group) RESOURCE_GROUP="${2:-}"; shift 2 ;;
    --storage-account) STORAGE_ACCOUNT="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [[ -z "$SUBSCRIPTION_ID" || -z "$RESOURCE_GROUP" || -z "$STORAGE_ACCOUNT" ]]; then
  echo "Subscription, resource group, and storage account must not be empty." >&2
  exit 2
fi

if ! command -v az >/dev/null 2>&1; then
  echo "Azure CLI is required. Install it and sign in with 'az login'." >&2
  exit 1
fi

if ! az account show >/dev/null 2>&1; then
  echo "No Azure CLI session found. Run 'az login' and rerun this script." >&2
  exit 1
fi

az account set --subscription "$SUBSCRIPTION_ID"

is_backend_managed_by() {
  [[ "$1" == "bootstrap-state-backend.sh" || "$1" == "Terraform" ]]
}

GROUP_MANAGED_BY=$(az group show \
  --name "$RESOURCE_GROUP" \
  --query "tags.ManagedBy" \
  --output tsv)
GROUP_APPLICATION=$(az group show \
  --name "$RESOURCE_GROUP" \
  --query "tags.Application" \
  --output tsv)

if ! is_backend_managed_by "$GROUP_MANAGED_BY" || [[ "$GROUP_APPLICATION" != "terraform-state" ]]; then
  echo "Refusing to delete resource group '$RESOURCE_GROUP': expected bootstrap ownership tags were not found." >&2
  exit 1
fi

if ! az storage account show \
  --name "$STORAGE_ACCOUNT" \
  --resource-group "$RESOURCE_GROUP" \
  --output none; then
  echo "Storage account '$STORAGE_ACCOUNT' was not found in resource group '$RESOURCE_GROUP'." >&2
  exit 1
fi

STORAGE_SCOPE=$(az storage account show \
  --name "$STORAGE_ACCOUNT" \
  --resource-group "$RESOURCE_GROUP" \
  --query id \
  --output tsv)
RESOURCE_COUNT=$(az resource list \
  --resource-group "$RESOURCE_GROUP" \
  --query "length(@)" \
  --output tsv)
TARGET_RESOURCE_COUNT=$(az resource list \
  --resource-group "$RESOURCE_GROUP" \
  --query "[?id=='$STORAGE_SCOPE'] | length(@)" \
  --output tsv)

if [[ "$RESOURCE_COUNT" != "1" || "$TARGET_RESOURCE_COUNT" != "1" ]]; then
  echo "Refusing deletion: resource group '$RESOURCE_GROUP' must contain only storage account '$STORAGE_ACCOUNT'." >&2
  exit 1
fi

MANAGED_BY=$(az storage account show \
  --name "$STORAGE_ACCOUNT" \
  --resource-group "$RESOURCE_GROUP" \
  --query "tags.ManagedBy" \
  --output tsv)
APPLICATION=$(az storage account show \
  --name "$STORAGE_ACCOUNT" \
  --resource-group "$RESOURCE_GROUP" \
  --query "tags.Application" \
  --output tsv)

if ! is_backend_managed_by "$MANAGED_BY" || [[ "$APPLICATION" != "terraform-state" ]]; then
  echo "Refusing to delete '$STORAGE_ACCOUNT': expected bootstrap ownership tags were not found." >&2
  exit 1
fi

LOCK_NOTES=$(az lock list \
  --resource-group "$RESOURCE_GROUP" \
  --resource-name "$STORAGE_ACCOUNT" \
  --resource-type "Microsoft.Storage/storageAccounts" \
  --query "[?name=='protect-tfstate'].notes | [0]" \
  --output tsv)

if [[ -n "$LOCK_NOTES" && "$LOCK_NOTES" != "None" ]]; then
  if [[ "$LOCK_NOTES" != "Terraform state backend must not be deleted." ]]; then
    echo "Refusing to remove lock 'protect-tfstate': its notes do not match the bootstrap lock." >&2
    exit 1
  fi

  echo "Removing the bootstrap CanNotDelete lock"
  az lock delete \
    --name "protect-tfstate" \
    --resource-group "$RESOURCE_GROUP" \
    --resource-name "$STORAGE_ACCOUNT" \
    --resource-type "Microsoft.Storage/storageAccounts" \
    --output none
fi

echo "Deleting storage account '$STORAGE_ACCOUNT' and its Terraform state"
az storage account delete \
  --name "$STORAGE_ACCOUNT" \
  --resource-group "$RESOURCE_GROUP" \
  --yes \
  --output none

REMAINING_RESOURCE_COUNT=$(az resource list \
  --resource-group "$RESOURCE_GROUP" \
  --query "length(@)" \
  --output tsv)

if [[ "$REMAINING_RESOURCE_COUNT" != "0" ]]; then
  echo "Storage account deleted, but resource group '$RESOURCE_GROUP' still contains resources; it was not deleted." >&2
  exit 1
fi

echo "Deleting empty resource group '$RESOURCE_GROUP'"
az group delete --name "$RESOURCE_GROUP" --yes

echo "Storage account and resource group deleted."
