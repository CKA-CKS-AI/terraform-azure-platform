#!/usr/bin/env bash
set -euo pipefail

require_env() {
  local name="$1"
  if [[ -z "${!name:-}" ]]; then
    echo "Required environment variable '$name' is not set." >&2
    exit 2
  fi
}

require_env AZURE_BACKEND_RG
require_env AZURE_BACKEND_STORAGE
require_env AZURE_BACKEND_CONTAINER
require_env RUNNER_TEMP
require_env GITHUB_RUN_ID
require_env GITHUB_RUN_ATTEMPT

NETWORK_MODE="${AZURE_BACKEND_NETWORK_MODE:-restricted}"
if [[ "$NETWORK_MODE" != "restricted" && "$NETWORK_MODE" != "demo-open" ]]; then
  echo "AZURE_BACKEND_NETWORK_MODE must be restricted or demo-open." >&2
  exit 2
fi

if ! command -v az >/dev/null 2>&1 || ! az account show >/dev/null 2>&1; then
  echo "Azure CLI must be installed and authenticated before opening backend access." >&2
  exit 1
fi

if ! command -v curl >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1 || ! command -v timeout >/dev/null 2>&1; then
  echo "curl, python3, and timeout are required to open and verify backend access." >&2
  exit 1
fi

STATE_FILE="$RUNNER_TEMP/terraform-backend-network-${GITHUB_RUN_ID}-${GITHUB_RUN_ATTEMPT}.state"
if [[ -e "$STATE_FILE" ]]; then
  echo "Temporary backend network state already exists at '$STATE_FILE'." >&2
  exit 1
fi

RUNNER_IP=$(curl --ipv4 --fail --silent --show-error --retry 3 --connect-timeout 10 https://api.ipify.org)
if ! python3 -c 'import ipaddress,sys; ipaddress.IPv4Address(sys.argv[1])' "$RUNNER_IP"; then
  echo "The runner egress lookup did not return a valid IPv4 address." >&2
  exit 1
fi

PUBLIC_ACCESS=$(az storage account show \
  --name "$AZURE_BACKEND_STORAGE" \
  --resource-group "$AZURE_BACKEND_RG" \
  --query publicNetworkAccess \
  --output tsv)
DEFAULT_ACTION=$(az storage account show \
  --name "$AZURE_BACKEND_STORAGE" \
  --resource-group "$AZURE_BACKEND_RG" \
  --query networkRuleSet.defaultAction \
  --output tsv)

if [[ "$PUBLIC_ACCESS" != "Enabled" && "$PUBLIC_ACCESS" != "Disabled" ]]; then
  echo "Unsupported backend publicNetworkAccess value '$PUBLIC_ACCESS'; refusing to change it." >&2
  exit 1
fi
if [[ "$DEFAULT_ACTION" != "Allow" && "$DEFAULT_ACTION" != "Deny" ]]; then
  echo "Unsupported backend network default action '$DEFAULT_ACTION'; refusing to change it." >&2
  exit 1
fi

IP_RULES=$(az storage account network-rule list \
  --account-name "$AZURE_BACKEND_STORAGE" \
  --resource-group "$AZURE_BACKEND_RG" \
  --query ipRules \
  --output json)
RULE_ALREADY_ALLOWS_RUNNER=$(python3 -c '
import ipaddress, json, sys
address = ipaddress.IPv4Address(sys.argv[1])
rules = json.load(sys.stdin) or []
for rule in rules:
    try:
        if address in ipaddress.ip_network(rule["ipAddressOrRange"], strict=False):
            print("true")
            break
    except (KeyError, ValueError):
        continue
else:
    print("false")
' "$RUNNER_IP" <<<"$IP_RULES")
RULE_ADDED=false
if [[ "$NETWORK_MODE" == "restricted" && "$RULE_ALREADY_ALLOWS_RUNNER" != "true" ]]; then
  RULE_ADDED=true
fi

umask 077
printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
  "$AZURE_BACKEND_RG" \
  "$AZURE_BACKEND_STORAGE" \
  "$PUBLIC_ACCESS" \
  "$DEFAULT_ACTION" \
  "$RUNNER_IP" \
  "$RULE_ADDED" > "$STATE_FILE"

if [[ "$NETWORK_MODE" == "demo-open" ]]; then
  echo "WARNING: Demo mode temporarily permits network access from all public IPs." >&2
  if [[ "$DEFAULT_ACTION" != "Allow" ]]; then
    az storage account update \
      --name "$AZURE_BACKEND_STORAGE" \
      --resource-group "$AZURE_BACKEND_RG" \
      --default-action Allow \
      --only-show-errors \
      --output none
  fi
elif [[ "$NETWORK_MODE" == "restricted" && "$DEFAULT_ACTION" != "Deny" ]]; then
  az storage account update \
    --name "$AZURE_BACKEND_STORAGE" \
    --resource-group "$AZURE_BACKEND_RG" \
    --default-action Deny \
    --only-show-errors \
    --output none
fi

if [[ "$RULE_ADDED" == "true" ]]; then
  az storage account network-rule add \
    --account-name "$AZURE_BACKEND_STORAGE" \
    --resource-group "$AZURE_BACKEND_RG" \
    --ip-address "$RUNNER_IP" \
    --only-show-errors \
    --output none
fi

if [[ "$PUBLIC_ACCESS" == "Disabled" ]]; then
  az storage account update \
    --name "$AZURE_BACKEND_STORAGE" \
    --resource-group "$AZURE_BACKEND_RG" \
    --public-network-access Enabled \
    --only-show-errors \
    --output none
fi

echo "Waiting for Azure AD data-plane access to the state container"
for attempt in {1..15}; do
  if probe_error=$(timeout 15s az storage blob list \
    --account-name "$AZURE_BACKEND_STORAGE" \
    --container-name "$AZURE_BACKEND_CONTAINER" \
    --auth-mode login \
    --num-results 1 \
    --only-show-errors \
    --output none 2>&1); then
    echo "State backend data-plane access is ready."
    break
  else
    probe_status=$?
  fi

  if [[ "$attempt" == "15" ]]; then
    echo "State backend access did not become available after 15 attempts." >&2
    if [[ "$probe_status" -eq 124 ]]; then
      echo "The final Azure Storage probe timed out; check backend network and firewall access." >&2
    else
      printf '%s\n' "$probe_error" >&2
    fi
    echo "Check the identity's Storage Blob Data Contributor assignment, Azure RBAC propagation, and the storage firewall; a 403 can have more than one cause." >&2
    exit 1
  fi

  echo "Backend access probe $attempt/15 failed or timed out; retrying in 5 seconds."
  sleep 5
done

echo "Temporarily enabled backend access for this runner; the existing public-access setting and firewall action will be restored by the cleanup step."
