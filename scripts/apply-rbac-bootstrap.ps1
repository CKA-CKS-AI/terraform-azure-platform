[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ClientId,
    [string]$ResourceGroupName,
    [string]$SubscriptionId,
    [string]$BackendResourceGroupName = 'stateresourcegroup',
    [string]$BackendStorageAccountName = 'devoplstate2026',
    [switch]$BackendOnly
)

# Idempotent: safe to run repeatedly. Adopts assignments created by hand, then applies.
$ErrorActionPreference = 'Stop'
$root = Join-Path $PSScriptRoot '..\rbac-bootstrap'

function Invoke-Native {
    param([scriptblock]$Command)
    $output = & $Command
    if ($LASTEXITCODE -ne 0) { throw "Command failed ($LASTEXITCODE): $Command" }
    $output
}

if (-not $BackendOnly -and -not $ResourceGroupName) {
    throw 'ResourceGroupName is required unless BackendOnly is specified.'
}

if (-not $SubscriptionId) { $SubscriptionId = Invoke-Native { az account show --query id -o tsv } }
$principalId = Invoke-Native { az ad sp show --id $ClientId --query id -o tsv }
$backendScope = Invoke-Native {
    az storage account show --subscription $SubscriptionId --resource-group $BackendResourceGroupName `
        --name $BackendStorageAccountName --query id -o tsv
}
if (-not $principalId -or -not $backendScope) {
    throw 'Could not resolve the service principal or backend storage account.'
}

$backendRoleCount = Invoke-Native {
    az role assignment list --subscription $SubscriptionId --assignee-object-id $principalId `
        --scope $backendScope --role 'Storage Blob Data Contributor' `
        --query "[?scope=='$backendScope'] | length(@)" -o tsv
}
if ($backendRoleCount -notmatch '^\d+$') {
    throw 'Could not determine whether the backend blob role is assigned.'
}
if ([int]$backendRoleCount -eq 0) {
    Write-Host "Granting Storage Blob Data Contributor on $backendScope"
    Invoke-Native {
        az role assignment create --subscription $SubscriptionId --assignee-object-id $principalId `
            --assignee-principal-type ServicePrincipal --role 'Storage Blob Data Contributor' `
            --scope $backendScope -o none
    } | Out-Null
}
else {
    Write-Host 'Storage Blob Data Contributor is already assigned on the backend.'
}

if ($BackendOnly) {
    Write-Host 'Backend permissions are configured. Allow time for Azure RBAC propagation.'
    return
}

$env:TF_VAR_subscription_id = $SubscriptionId
$env:TF_VAR_principal_id = $principalId
$env:TF_VAR_resource_group_name = $ResourceGroupName
$stateFile = Join-Path $root "terraform.$SubscriptionId.$ResourceGroupName.$principalId.tfstate"

Push-Location $root
try {
    Invoke-Native { terraform init -input=false } | Out-Null
    $state = @()
    if (Test-Path -LiteralPath $stateFile) {
        $state = @(Invoke-Native { terraform state list "-state=$stateFile" })
    }

    $scope = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName"
    $targets = @{
        'azurerm_role_assignment.locks_contributor'   = 'Locks Contributor'
        'azurerm_role_assignment.rbac_administrator'  = 'Role Based Access Control Administrator'
    }
    foreach ($address in $targets.Keys) {
        if ($state -contains $address) { continue }
        $existingId = Invoke-Native {
            az role assignment list --assignee $principalId --scope $scope --role $targets[$address] `
                --query "[?scope=='$scope'] | [0].id" -o tsv
        }
        if ($existingId) {
            Write-Host "Importing existing assignment: $address"
            Invoke-Native { terraform import -input=false "-state=$stateFile" $address $existingId } | Out-Null
        }
    }

    Invoke-Native { terraform apply -input=false -auto-approve "-state=$stateFile" }
}
finally {
    Pop-Location
}
