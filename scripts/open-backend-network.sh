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
require_env RUNNER_TEMP
require_env GITHUB_RUN_ID
require_env GITHUB_RUN_ATTEMPT

if ! command -v az >/dev/null 2>&1 || ! az account show >/dev/null 2>&1; then
  echo "Azure CLI must be installed and authenticated before opening backend access." >&2
  exit 1
fi

if ! command -v curl >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1; then
  echo "curl and python3 are required to determine and validate the runner's IPv4 egress." >&2
  exit 1
fi

STATE_FILE="$RUNNER_TEMP/terraform-backend-network-${GITHUB_RUN_ID}-${GITHUB_RUN_ATTEMPT}.state"
if [[ -e "$STATE_FILE" ]]; then
  echo "Temporary backend network state already exists at '$STATE_FILE'." >&2
  exit 1
fi

RUNNER_IP="${AZURE_BACKEND_RUNNER_IP:-$(curl --ipv4 --fail --silent --show-error --retry 3 --connect-timeout 10 https://api.ipify.org)}"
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
if [[ "$RULE_ALREADY_ALLOWS_RUNNER" != "true" ]]; then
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

if [[ "$DEFAULT_ACTION" != "Deny" ]]; then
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
for attempt in {1..30}; do
  if [[ -n "${AZURE_BACKEND_CONTAINER:-}" ]]; then
    probe_error=$(az storage blob list \
      --account-name "$AZURE_BACKEND_STORAGE" \
      --container-name "$AZURE_BACKEND_CONTAINER" \
      --auth-mode login \
      --num-results 1 \
      --only-show-errors \
      --output none 2>&1) && probe_succeeded=true || probe_succeeded=false
  else
    probe_error=$(az storage container list \
      --account-name "$AZURE_BACKEND_STORAGE" \
      --auth-mode login \
      --only-show-errors \
      --output none 2>&1) && probe_succeeded=true || probe_succeeded=false
  fi

  if [[ "$probe_succeeded" == "true" ]]; then
    echo "State backend data-plane access is ready."
    break
  fi

  if [[ "$attempt" == "30" ]]; then
    echo "State backend access did not become available after five minutes." >&2
    printf '%s\n' "$probe_error" >&2
    exit 1
  fi

  sleep 10
done

echo "Temporarily enabled backend access for this runner; the existing public-access setting and firewall action will be restored by the cleanup step."
