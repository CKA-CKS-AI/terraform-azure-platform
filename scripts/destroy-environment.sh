#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Destroy one Terraform-managed workload environment while preserving its remote state backend.

Usage:
  ./scripts/destroy-environment.sh --environment dev|prod [options]

Options:
  --subscription-id ID             Defaults to AZURE_SUBSCRIPTION_ID, TF_VAR_subscription_id,
                                   or the currently selected Azure CLI subscription.
  --backend-resource-group NAME    Defaults to stateresourcegroup.
  --backend-storage-account NAME  Defaults to devoplstate2026.
  --backend-container NAME        Defaults to dev-tfstate.
  --shared-var-file PATH          Defaults to environments/shared.tfvars when present.
  -h, --help                      Show this help.

The script displays a Terraform destroy plan and requires typing "destroy-<environment>"
before applying it. Azure CLI credentials need access to the workload and remote state.
The bootstrap SSH public key is read from TF_VAR_bootstrap_ssh_public_key or recovered
from the existing VM in Terraform state. The script does not prompt for it.
EOF
}

require_value() {
  if [[ $# -lt 2 || -z "$2" ]]; then
    echo "Option '$1' requires a value." >&2
    exit 2
  fi
}

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
INFRA_DIR="$REPO_ROOT/infrastructure"
ENVIRONMENT=""
SUBSCRIPTION_ID="${AZURE_SUBSCRIPTION_ID:-${TF_VAR_subscription_id:-}}"
BACKEND_RESOURCE_GROUP="${AZURE_BACKEND_RG:-stateresourcegroup}"
BACKEND_STORAGE_ACCOUNT="${AZURE_BACKEND_STORAGE:-devoplstate2026}"
BACKEND_CONTAINER="${AZURE_BACKEND_CONTAINER:-dev-tfstate}"
SHARED_VAR_FILE="$REPO_ROOT/environments/shared.tfvars"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --environment)
      require_value "$1" "${2:-}"
      ENVIRONMENT="$2"
      shift 2
      ;;
    --subscription-id)
      require_value "$1" "${2:-}"
      SUBSCRIPTION_ID="$2"
      shift 2
      ;;
    --backend-resource-group)
      require_value "$1" "${2:-}"
      BACKEND_RESOURCE_GROUP="$2"
      shift 2
      ;;
    --backend-storage-account)
      require_value "$1" "${2:-}"
      BACKEND_STORAGE_ACCOUNT="$2"
      shift 2
      ;;
    --backend-container)
      require_value "$1" "${2:-}"
      BACKEND_CONTAINER="$2"
      shift 2
      ;;
    --shared-var-file)
      require_value "$1" "${2:-}"
      SHARED_VAR_FILE="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$ENVIRONMENT" != "dev" && "$ENVIRONMENT" != "prod" ]]; then
  echo "Specify --environment dev or --environment prod." >&2
  usage >&2
  exit 2
fi

if ! command -v az >/dev/null 2>&1; then
  echo "Azure CLI is required. Install it and sign in with 'az login'." >&2
  exit 1
fi

if ! CURRENT_SUBSCRIPTION_ID="$(az account show --query id --output tsv)"; then
  echo "No Azure CLI session found. Run 'az login' and rerun this script." >&2
  exit 1
fi

if [[ -z "$SUBSCRIPTION_ID" ]]; then
  SUBSCRIPTION_ID="$CURRENT_SUBSCRIPTION_ID"
fi

if [[ -z "$BACKEND_RESOURCE_GROUP" || -z "$BACKEND_STORAGE_ACCOUNT" || -z "$BACKEND_CONTAINER" ]]; then
  echo "Backend resource group, storage account, and container must not be empty." >&2
  exit 2
fi

if [[ ! -f "$REPO_ROOT/environments/$ENVIRONMENT/backend.hcl" || ! -f "$REPO_ROOT/environments/$ENVIRONMENT/terraform.tfvars" ]]; then
  echo "Environment files for '$ENVIRONMENT' were not found." >&2
  exit 1
fi

if [[ -n "$SHARED_VAR_FILE" && ! -f "$SHARED_VAR_FILE" ]]; then
  echo "Shared variable file '$SHARED_VAR_FILE' was not found." >&2
  echo "Create it, pass --shared-var-file, or leave it absent and provide all required TF_VAR_* values." >&2
  exit 1
fi

az account set --subscription "$SUBSCRIPTION_ID"
export ARM_SUBSCRIPTION_ID="$SUBSCRIPTION_ID"
export ARM_USE_CLI=true
export ARM_USE_AZUREAD=true
export TF_VAR_subscription_id="$SUBSCRIPTION_ID"

if ! az group show --name "$BACKEND_RESOURCE_GROUP" --output none >/dev/null 2>&1; then
  echo "Remote state resource group '$BACKEND_RESOURCE_GROUP' is missing or inaccessible in subscription '$SUBSCRIPTION_ID'." >&2
  echo "Refusing to initialize Terraform without the existing remote state. Restore the backend before retrying." >&2
  exit 1
fi

if ! az storage account show \
  --name "$BACKEND_STORAGE_ACCOUNT" \
  --resource-group "$BACKEND_RESOURCE_GROUP" \
  --output none >/dev/null 2>&1; then
  echo "Remote state storage account '$BACKEND_STORAGE_ACCOUNT' is missing or inaccessible in '$BACKEND_RESOURCE_GROUP'." >&2
  echo "Refusing to initialize Terraform without the existing remote state. Restore the backend before retrying." >&2
  exit 1
fi

if ! command -v terraform >/dev/null 2>&1; then
  echo "Terraform is required. Install the version allowed by infrastructure/versions.tf." >&2
  exit 1
fi

VAR_ARGS=()
if [[ -n "$SHARED_VAR_FILE" ]]; then
  VAR_ARGS+=("-var-file=$SHARED_VAR_FILE")
fi
VAR_ARGS+=("-var-file=$REPO_ROOT/environments/$ENVIRONMENT/terraform.tfvars")
VAR_ARGS+=("-var=subscription_id=$SUBSCRIPTION_ID")

PLAN_FILE="$INFRA_DIR/.destroy-$ENVIRONMENT-$$.tfplan"
trap 'rm -f -- "$PLAN_FILE"' EXIT

cd "$INFRA_DIR"

terraform init -input=false -reconfigure \
  -backend-config="../environments/$ENVIRONMENT/backend.hcl" \
  -backend-config="resource_group_name=$BACKEND_RESOURCE_GROUP" \
  -backend-config="storage_account_name=$BACKEND_STORAGE_ACCOUNT" \
  -backend-config="container_name=$BACKEND_CONTAINER"

if [[ -z "${TF_VAR_bootstrap_ssh_public_key:-}" ]]; then
  VM_STATE="$(terraform state show -no-color module.compute.azurerm_linux_virtual_machine.this 2>/dev/null)" || {
    echo "Could not recover the VM SSH public key from Terraform state." >&2
    echo "Set TF_VAR_bootstrap_ssh_public_key to a valid OpenSSH public key and rerun." >&2
    exit 2
  }
  TF_VAR_bootstrap_ssh_public_key="$(
    sed -nE 's/^[[:space:]]*public_key[[:space:]]*=[[:space:]]*"([^"]+)"[[:space:]]*$/\1/p' <<<"$VM_STATE" |
      head -n 1
  )"
fi

if [[ -z "$TF_VAR_bootstrap_ssh_public_key" ]]; then
  echo "Terraform state did not contain the VM SSH public key." >&2
  echo "Set TF_VAR_bootstrap_ssh_public_key to a valid OpenSSH public key and rerun." >&2
  exit 2
fi
export TF_VAR_bootstrap_ssh_public_key

terraform plan -destroy -input=false "${VAR_ARGS[@]}" -out="$PLAN_FILE"
terraform show -no-color "$PLAN_FILE"

EXPECTED_CONFIRMATION="destroy-$ENVIRONMENT"
read -r -p "Type '$EXPECTED_CONFIRMATION' to apply this destroy plan: " CONFIRMATION
if [[ "$CONFIRMATION" != "$EXPECTED_CONFIRMATION" ]]; then
  echo "Destroy cancelled. Remote state and Azure resources were not changed."
  exit 1
fi

terraform apply -input=false "$PLAN_FILE"
echo "Environment '$ENVIRONMENT' destroyed. Its remote state backend was preserved."
