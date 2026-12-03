#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Create or reconcile an Azure Storage backend for Terraform state operations.

Usage:
  ./scripts/bootstrap-state-backend.sh \
    [--subscription-id <subscription-id>] \
    [--location <azure-region>] \
    [--resource-group <resource-group-name>] \
    [--storage-account <globally-unique-storage-account-name>] \
    [--container <container-name>] \
    [--allowed-ip <public-ipv4-address>] \
    [--ephemeral-allowed-ip] \
    [--owner <owner>] \
    [--cost-center <cost-center>] \
    [--terraform-principal-id <service-principal-object-id>] \
    [--skip-lock]

The script requires an authenticated Azure CLI session. It grants the signed-in
user Storage Blob Data Contributor when an interactive user is present. Pass
--terraform-principal-id to grant the GitHub OIDC service principal the same
backend data-plane permission. The caller also needs permission to create the
resource group, storage resources, role assignment, and deletion lock.

The checked-in defaults target the current local test backend. The script detects the
caller public IP automatically when --allowed-ip is omitted and curl is available.
Use --ephemeral-allowed-ip in CI to remove a firewall rule added by this run.

The storage firewall allows only the configured IP plus AzureServices bypass; a
local IP rule will not permit GitHub-hosted runners. CI should pass
--ephemeral-allowed-ip so the runner rule is removed after bootstrap.
EOF
}

require_value() {
  local name="$1"
  local value="$2"

  if [[ -z "$value" ]]; then
    echo "Missing required argument: $name" >&2
    usage >&2
    exit 2
  fi
}

SUBSCRIPTION_ID="47ec0b7d-108b-4f6e-bf10-2f3334ccf901"
LOCATION="eastus"
RESOURCE_GROUP="stateresourcegroup"
STORAGE_ACCOUNT="devoplstate2026"
CONTAINER="dev-tfstate"
ALLOWED_IP="${ALLOWED_IP:-}"
OWNER="platform-team@contoso.com"
COST_CENTER="CC0000"
TERRAFORM_PRINCIPAL_ID="${TERRAFORM_PRINCIPAL_ID:-}"
CREATE_LOCK=true
EPHEMERAL_ALLOWED_IP=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --subscription-id) SUBSCRIPTION_ID="${2:-}"; shift 2 ;;
    --location) LOCATION="${2:-}"; shift 2 ;;
    --resource-group) RESOURCE_GROUP="${2:-}"; shift 2 ;;
    --storage-account) STORAGE_ACCOUNT="${2:-}"; shift 2 ;;
    --container) CONTAINER="${2:-}"; shift 2 ;;
    --allowed-ip) ALLOWED_IP="${2:-}"; shift 2 ;;
    --ephemeral-allowed-ip) EPHEMERAL_ALLOWED_IP=true; shift ;;
    --owner) OWNER="${2:-}"; shift 2 ;;
    --cost-center) COST_CENTER="${2:-}"; shift 2 ;;
    --terraform-principal-id) TERRAFORM_PRINCIPAL_ID="${2:-}"; shift 2 ;;
    --skip-lock) CREATE_LOCK=false; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

require_value "--subscription-id" "$SUBSCRIPTION_ID"
require_value "--location" "$LOCATION"
require_value "--resource-group" "$RESOURCE_GROUP"
require_value "--storage-account" "$STORAGE_ACCOUNT"
require_value "--container" "$CONTAINER"

if ! command -v az >/dev/null 2>&1; then
  echo "Azure CLI is required. Install it and sign in with 'az login'." >&2
  exit 1
fi

if ! az account show >/dev/null 2>&1; then
  echo "No Azure CLI session found. Run 'az login' and rerun this script." >&2
  exit 1
fi

if [[ -z "$ALLOWED_IP" ]] && command -v curl >/dev/null 2>&1; then
  ALLOWED_IP=$(curl --ipv4 --fail --silent --show-error --max-time 10 https://api.ipify.org || true)
fi

require_value "--allowed-ip (or an internet connection for automatic detection)" "$ALLOWED_IP"

if [[ ! "$STORAGE_ACCOUNT" =~ ^[a-z0-9]{3,24}$ ]]; then
  echo "Storage account names must be 3-24 lowercase letters or numbers." >&2
  exit 2
fi

if [[ ! "$CONTAINER" =~ ^[a-z0-9]([a-z0-9-]{1,61}[a-z0-9])?$ ]]; then
  echo "Container names must be 3-63 lowercase letters, numbers, or hyphens." >&2
  exit 2
fi

if [[ "$ALLOWED_IP" == */* ]]; then
  echo "Azure Storage firewall rules require a plain IPv4 address; omit CIDR notation such as /32." >&2
  exit 2
fi

az account set --subscription "$SUBSCRIPTION_ID"

RULE_ADDED=false
cleanup_ephemeral_network_rule() {
  if [[ "$EPHEMERAL_ALLOWED_IP" != true || "$RULE_ADDED" != true ]]; then
    return
  fi

  if ! az storage account network-rule remove \
    --resource-group "$RESOURCE_GROUP" \
    --account-name "$STORAGE_ACCOUNT" \
    --ip-address "$ALLOWED_IP" \
    --output none; then
    echo "Could not remove temporary backend firewall rule for '$ALLOWED_IP'." >&2
    return 1
  fi
  echo "Removed temporary backend firewall rule for $ALLOWED_IP."
}
trap cleanup_ephemeral_network_rule EXIT

echo "Ensuring resource group exists: $RESOURCE_GROUP"
az group create \
  --name "$RESOURCE_GROUP" \
  --location "$LOCATION" \
  --tags "Environment=platform" "Application=terraform-state" "Owner=$OWNER" "CostCenter=$COST_CENTER" "ManagedBy=bootstrap-state-backend.sh" \
  --output none

if ! az storage account show --name "$STORAGE_ACCOUNT" --resource-group "$RESOURCE_GROUP" >/dev/null 2>&1; then
  AVAILABLE=$(az storage account check-name --name "$STORAGE_ACCOUNT" --query nameAvailable --output tsv)
  if [[ "$AVAILABLE" != "true" ]]; then
    echo "Storage account '$STORAGE_ACCOUNT' is unavailable or exists in another resource group." >&2
    exit 1
  fi

  echo "Creating storage account: $STORAGE_ACCOUNT"
  az storage account create \
    --name "$STORAGE_ACCOUNT" \
    --resource-group "$RESOURCE_GROUP" \
    --location "$LOCATION" \
    --sku "Standard_LRS" \
    --kind "StorageV2" \
    --https-only true \
    --min-tls-version "TLS1_2" \
    --allow-blob-public-access false \
    --allow-shared-key-access false \
    --public-network-access "Enabled" \
    --tags "Environment=platform" "Application=terraform-state" "Owner=$OWNER" "CostCenter=$COST_CENTER" "ManagedBy=bootstrap-state-backend.sh" \
    --output none
fi

echo "Applying storage data-protection settings"
az storage account blob-service-properties update \
  --account-name "$STORAGE_ACCOUNT" \
  --resource-group "$RESOURCE_GROUP" \
  --enable-versioning true \
  --enable-delete-retention true \
  --delete-retention-days 30 \
  --enable-container-delete-retention true \
  --container-delete-retention-days 30 \
  --output none

echo "Restricting storage firewall access to: $ALLOWED_IP"
az storage account update \
  --name "$STORAGE_ACCOUNT" \
  --resource-group "$RESOURCE_GROUP" \
  --public-network-access Enabled \
  --default-action Deny \
  --bypass AzureServices \
  --output none

EXISTING_IP_RULE_COUNT=$(az storage account network-rule list \
  --resource-group "$RESOURCE_GROUP" \
  --account-name "$STORAGE_ACCOUNT" \
  --query "ipRules[?ipAddressOrRange=='$ALLOWED_IP'] | length(@)" \
  --output tsv)
if [[ "$EXISTING_IP_RULE_COUNT" == "0" ]]; then
  az storage account network-rule add \
    --resource-group "$RESOURCE_GROUP" \
    --account-name "$STORAGE_ACCOUNT" \
    --ip-address "$ALLOWED_IP" \
    --output none
  RULE_ADDED=true
fi

STORAGE_SCOPE=$(az storage account show \
  --name "$STORAGE_ACCOUNT" \
  --resource-group "$RESOURCE_GROUP" \
  --query id \
  --output tsv)

ensure_blob_role() {
  local principal_id="$1"
  local principal_type="$2"

  local existing_count
  existing_count=$(MSYS_NO_PATHCONV=1 az role assignment list \
    --assignee-object-id "$principal_id" \
    --scope "$STORAGE_SCOPE" \
    --query "[?roleDefinitionName=='Storage Blob Data Contributor'] | length(@)" \
    --output tsv)

  if [[ "$existing_count" == "0" ]]; then
    echo "Granting Storage Blob Data Contributor to $principal_type $principal_id"
    MSYS_NO_PATHCONV=1 az role assignment create \
      --assignee-object-id "$principal_id" \
      --assignee-principal-type "$principal_type" \
      --role "Storage Blob Data Contributor" \
      --scope "$STORAGE_SCOPE" \
      --output none
  fi
}

LOCAL_USER_OBJECT_ID=""
if LOCAL_USER_OBJECT_ID=$(az ad signed-in-user show --query id --output tsv 2>/dev/null) &&
  [[ -n "$LOCAL_USER_OBJECT_ID" ]]; then
  ensure_blob_role "$LOCAL_USER_OBJECT_ID" "User"
elif [[ -z "$TERRAFORM_PRINCIPAL_ID" ]]; then
  echo "No interactive Azure user was found; pass --terraform-principal-id for service-principal authentication." >&2
  exit 1
fi

if [[ -n "$TERRAFORM_PRINCIPAL_ID" ]]; then
  ensure_blob_role "$TERRAFORM_PRINCIPAL_ID" "ServicePrincipal"
fi

echo "Waiting for Azure RBAC propagation before creating the state container"
for attempt in {1..30}; do
  if az storage container create \
    --account-name "$STORAGE_ACCOUNT" \
    --name "$CONTAINER" \
    --auth-mode login \
    --public-access off \
    --output none; then
    break
  fi

  if [[ "$attempt" == "30" ]]; then
    echo "Could not create the container after waiting five minutes for RBAC propagation." >&2
    exit 1
  fi

  sleep 10
done

if [[ "$CREATE_LOCK" == true ]]; then
  if ! az lock show \
    --name "protect-tfstate" \
    --resource-group "$RESOURCE_GROUP" \
    --resource-name "$STORAGE_ACCOUNT" \
    --resource-type "Microsoft.Storage/storageAccounts" >/dev/null 2>&1; then
    echo "Creating CanNotDelete lock on the state storage account"
    az lock create \
      --name "protect-tfstate" \
      --lock-type CanNotDelete \
      --resource-group "$RESOURCE_GROUP" \
      --resource-name "$STORAGE_ACCOUNT" \
      --resource-type "Microsoft.Storage/storageAccounts" \
      --notes "Terraform state backend must not be deleted." \
      --output none
  fi
fi

cat <<EOF

Terraform backend is ready.

Run this command from the repository root:

terraform -chdir=infrastructure init -reconfigure \\
  -backend-config=../environments/dev/backend.hcl \\
  -backend-config="resource_group_name=$RESOURCE_GROUP" \\
  -backend-config="storage_account_name=$STORAGE_ACCOUNT" \\
  -backend-config="container_name=$CONTAINER"

EOF
