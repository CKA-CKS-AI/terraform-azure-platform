[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ClientId,
    [Parameter(Mandatory)][string]$ResourceGroupName,
    [string]$SubscriptionId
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

if (-not $SubscriptionId) { $SubscriptionId = Invoke-Native { az account show --query id -o tsv } }
$principalId = Invoke-Native { az ad sp show --id $ClientId --query id -o tsv }

$env:TF_VAR_subscription_id = $SubscriptionId
$env:TF_VAR_principal_id = $principalId
$env:TF_VAR_resource_group_name = $ResourceGroupName

Push-Location $root
try {
    Invoke-Native { terraform init -input=false } | Out-Null
    $state = @(Invoke-Native { terraform state list })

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
            Invoke-Native { terraform import -input=false $address $existingId } | Out-Null
        }
    }

    Invoke-Native { terraform apply -input=false -auto-approve }
}
finally {
    Pop-Location
}
