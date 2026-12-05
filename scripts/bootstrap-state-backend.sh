#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Create or reconcile an Azure Storage backend for local Terraform state operations.

Usage:
  ./scripts/bootstrap-state-backend.sh \
    [--subscription-id <subscription-id>] \
    [--location <azure-region>] \
    [--resource-group <resource-group-name>] \
    [--storage-account <globally-unique-storage-account-name>] \
    [--container <container-name>] \
    [--allowed-ip <public-ipv4-address>] \
    [--owner <owner>] \
    [--cost-center <cost-center>] \
    (--terraform-client-id <application-client-id> | --terraform-principal-id <service-principal-object-id> | --local-only) \
    [--skip-lock]

The script requires an interactive Azure CLI sign-in. It grants the signed-in user
Storage Blob Data Contributor. Pass the GitHub AZURE_CLIENT_ID as
--terraform-client-id, or its service principal object ID as
--terraform-principal-id, to grant the pipeline the same permission. Use
--local-only only for a backend that will not be used by GitHub workflows.

The checked-in defaults target the current local test backend. The script detects the
caller public IP automatically when --allowed-ip is omitted and curl is available.

Use the public IPv4 address of the machine running Terraform. A firewall
that permits only a local IP will not permit GitHub-hosted runners; use a self-hosted
runner with a known egress IP or add an approved egress range before GitHub deployment.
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
TERRAFORM_CLIENT_ID=""
CREATE_LOCK=true
LOCAL_ONLY=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --subscription-id) SUBSCRIPTION_ID="${2:-}"; shift 2 ;;
    --location) LOCATION="${2:-}"; shift 2 ;;
    --resource-group) RESOURCE_GROUP="${2:-}"; shift 2 ;;
    --storage-account) STORAGE_ACCOUNT="${2:-}"; shift 2 ;;
    --container) CONTAINER="${2:-}"; shift 2 ;;
    --allowed-ip) ALLOWED_IP="${2:-}"; shift 2 ;;
    --owner) OWNER="${2:-}"; shift 2 ;;
    --cost-center) COST_CENTER="${2:-}"; shift 2 ;;
    --terraform-principal-id) TERRAFORM_PRINCIPAL_ID="${2:-}"; shift 2 ;;
    --terraform-client-id) TERRAFORM_CLIENT_ID="${2:-}"; shift 2 ;;
    --local-only) LOCAL_ONLY=true; shift ;;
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

if [[ -n "$TERRAFORM_CLIENT_ID" && -n "$TERRAFORM_PRINCIPAL_ID" ]] || \
   [[ "$LOCAL_ONLY" == true && ( -n "$TERRAFORM_PRINCIPAL_ID" || -n "$TERRAFORM_CLIENT_ID" ) ]]; then
  echo "Use only one of --local-only, --terraform-client-id, or --terraform-principal-id." >&2
  exit 2
fi
if [[ "$LOCAL_ONLY" == false ]]; then
  identity_id="${TERRAFORM_CLIENT_ID:-$TERRAFORM_PRINCIPAL_ID}"
  require_value "--terraform-client-id or --terraform-principal-id, or --local-only" "$identity_id"
  if [[ ! "$identity_id" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then
    echo "The Terraform client ID or service principal object ID must be in UUID format." >&2
    exit 2
  fi
fi

if ! command -v az >/dev/null 2>&1; then
  echo "Azure CLI is required. Install it and sign in with 'az login'." >&2
  exit 1
fi

if ! az account show >/dev/null 2>&1; then
  echo "No Azure CLI session found. Run 'az login' and rerun this script." >&2
  exit 1
fi

if [[ -z "$ALLOWED_IP" ]] && command -v curl >/dev/null 2>&1; then
  ALLOWED_IP=$(curl --fail --silent --show-error --max-time 10 https://api.ipify.org || true)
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

if [[ "$LOCAL_ONLY" == false ]]; then
  if ! resolved_principal_id=$(az ad sp show --id "$identity_id" --query id --output tsv); then
    echo "Could not resolve the GitHub deployment service principal in the signed-in tenant." >&2
    exit 1
  fi
  if [[ ! "$resolved_principal_id" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then
    echo "Azure returned an invalid service principal object ID." >&2
    exit 1
  fi
  if [[ -n "$TERRAFORM_PRINCIPAL_ID" && "${resolved_principal_id,,}" != "${TERRAFORM_PRINCIPAL_ID,,}" ]]; then
    echo "--terraform-principal-id must be the service principal object ID, not its application/client ID." >&2
    exit 2
  fi
  TERRAFORM_PRINCIPAL_ID="$resolved_principal_id"
fi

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
az storage account network-rule add \
  --resource-group "$RESOURCE_GROUP" \
  --account-name "$STORAGE_ACCOUNT" \
  --ip-address "$ALLOWED_IP" \
  --output none

az storage account update \
  --name "$STORAGE_ACCOUNT" \
  --resource-group "$RESOURCE_GROUP" \
  --default-action Deny \
  --public-network-access Enabled \
  --bypass AzureServices \
  --output none

STORAGE_SCOPE=$(az storage account show \
  --name "$STORAGE_ACCOUNT" \
  --resource-group "$RESOURCE_GROUP" \
  --query id \
  --output tsv)

LOCAL_USER_OBJECT_ID=$(az ad signed-in-user show --query id --output tsv)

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

ensure_blob_role "$LOCAL_USER_OBJECT_ID" "User"

if [[ -n "$TERRAFORM_PRINCIPAL_ID" ]]; then
  ensure_blob_role "$TERRAFORM_PRINCIPAL_ID" "ServicePrincipal"
fi

echo "Waiting for Azure RBAC propagation before creating the state container"
for attempt in {1..12}; do
  if az storage container create \
    --account-name "$STORAGE_ACCOUNT" \
    --name "$CONTAINER" \
    --auth-mode login \
    --public-access off \
    --output none; then
    break
  fi

  if [[ "$attempt" == "12" ]]; then
    echo "Could not create the container after waiting for RBAC propagation." >&2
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

The backend permits the bootstrap machine's IP and any existing firewall rules.
GitHub workflows temporarily open runner access and restore the prior settings.
Azure role propagation can take several minutes; verify access in a workflow run.

Run this command from the repository root:

terraform -chdir=infrastructure init -reconfigure \\
  -backend-config=../environments/dev/backend.hcl \\
  -backend-config="resource_group_name=$RESOURCE_GROUP" \\
  -backend-config="storage_account_name=$STORAGE_ACCOUNT" \\
  -backend-config="container_name=$CONTAINER"

EOF
