#!/usr/bin/env bash
set -euo pipefail

require_env() {
  local name="$1"
  if [[ -z "${!name:-}" ]]; then
    echo "Required environment variable '$name' is not set." >&2
    exit 2
  fi
}

require_env RUNNER_TEMP
require_env GITHUB_RUN_ID
require_env GITHUB_RUN_ATTEMPT

STATE_FILE="$RUNNER_TEMP/terraform-backend-network-${GITHUB_RUN_ID}-${GITHUB_RUN_ATTEMPT}.state"
if [[ ! -f "$STATE_FILE" ]]; then
  echo "No temporary backend network change was recorded for this job."
  exit 0
fi

if ! command -v az >/dev/null 2>&1 || ! az account show >/dev/null 2>&1; then
  echo "Azure CLI is not authenticated; backend network settings were not restored." >&2
  exit 1
fi

IFS=$'\t' read -r RESOURCE_GROUP STORAGE_ACCOUNT PRIOR_PUBLIC_ACCESS PRIOR_DEFAULT_ACTION RUNNER_IP RULE_ADDED < "$STATE_FILE"
if [[ -z "$RESOURCE_GROUP" || -z "$STORAGE_ACCOUNT" || -z "$PRIOR_PUBLIC_ACCESS" || -z "$PRIOR_DEFAULT_ACTION" || -z "$RUNNER_IP" ]]; then
  echo "Temporary backend network state is incomplete at '$STATE_FILE'." >&2
  exit 1
fi

STATUS=0

if [[ "$PRIOR_PUBLIC_ACCESS" == "Disabled" ]]; then
  if az storage account update \
    --name "$STORAGE_ACCOUNT" \
    --resource-group "$RESOURCE_GROUP" \
    --public-network-access Disabled \
    --only-show-errors \
    --output none; then
    :
  else
    echo "Could not restore public-network-disabled mode; attempting fail-closed cleanup." >&2
    if az storage account update \
      --name "$STORAGE_ACCOUNT" \
      --resource-group "$RESOURCE_GROUP" \
      --default-action Deny \
      --only-show-errors \
      --output none; then
      if [[ "$RULE_ADDED" == "true" ]] && ! az storage account network-rule remove \
        --account-name "$STORAGE_ACCOUNT" \
        --resource-group "$RESOURCE_GROUP" \
        --ip-address "$RUNNER_IP" \
        --only-show-errors \
        --output none; then
        STATUS=1
      fi
    else
      echo "Could not enforce a Deny default action. The temporary runner rule is being left in place rather than risking a wider exposure." >&2
    fi
    echo "Manual review is required for '$STORAGE_ACCOUNT' in '$RESOURCE_GROUP'." >&2
    exit 1
  fi
fi

if [[ "$RULE_ADDED" == "true" ]]; then
  if ! az storage account network-rule remove \
    --account-name "$STORAGE_ACCOUNT" \
    --resource-group "$RESOURCE_GROUP" \
    --ip-address "$RUNNER_IP" \
    --only-show-errors \
    --output none; then
    echo "Could not remove the temporary runner IP rule." >&2
    STATUS=1
  fi
fi

if [[ "$PRIOR_DEFAULT_ACTION" == "Allow" || "$PRIOR_DEFAULT_ACTION" == "Deny" ]]; then
  if ! az storage account update \
    --name "$STORAGE_ACCOUNT" \
    --resource-group "$RESOURCE_GROUP" \
    --default-action "$PRIOR_DEFAULT_ACTION" \
    --only-show-errors \
    --output none; then
    echo "Could not restore the backend's original network default action '$PRIOR_DEFAULT_ACTION'." >&2
    STATUS=1
  fi
fi

if [[ "$STATUS" -eq 0 ]]; then
  rm -- "$STATE_FILE"
  echo "Backend network settings restored."
else
  echo "Manual review is required for '$STORAGE_ACCOUNT' in '$RESOURCE_GROUP'; state retained at '$STATE_FILE'." >&2
  exit 1
fi
