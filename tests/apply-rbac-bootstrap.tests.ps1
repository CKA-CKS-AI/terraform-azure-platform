$ErrorActionPreference = 'Stop'
$bootstrap = Join-Path $PSScriptRoot '..\scripts\apply-rbac-bootstrap.ps1'
$global:mockRbacCalls = @()
$global:mockBlobAssigned = $false
$global:mockFailRoleLookup = $false
$global:mockStateExists = $false

function Test-Path {
    param([string]$LiteralPath)
    return $global:mockStateExists
}

function az {
    $global:mockRbacCalls += 'az ' + ($args -join ' ')
    $global:LASTEXITCODE = 0
    if ($args[0] -eq 'ad') { return 'principal-id' }
    if ($args[0] -eq 'storage') { return '/subscriptions/sub/resourceGroups/state/providers/Microsoft.Storage/storageAccounts/backend' }
    if ($args[0] -eq 'role' -and $args[2] -eq 'list') {
        if ($global:mockFailRoleLookup) { $global:LASTEXITCODE = 1; return }
        if ($global:mockBlobAssigned) { return '1' }
        return '0'
    }
}

function terraform {
    $global:mockRbacCalls += 'terraform ' + ($args -join ' ')
    $global:LASTEXITCODE = 0
    if ($args[0] -eq 'state') {
        return 'azurerm_role_assignment.locks_contributor', 'azurerm_role_assignment.rbac_administrator'
    }
}

function Assert-CallCount {
    param([string]$Prefix, [int]$Expected)
    $count = @($global:mockRbacCalls | Where-Object { $_ -like "$Prefix*" }).Count
    if ($count -ne $Expected) { throw "Expected $Expected calls matching '$Prefix', got $count." }
}

$parameters = @{
    ClientId = 'client-id'
    SubscriptionId = 'sub'
    BackendResourceGroupName = 'state'
    BackendStorageAccountName = 'backend'
}

& $bootstrap @parameters -BackendOnly
Assert-CallCount 'az role assignment create' 1
Assert-CallCount 'terraform ' 0

$global:mockRbacCalls = @()
& $bootstrap -ClientId 'client-id' -SubscriptionId 'sub' -BackendOnly
Assert-CallCount 'az storage account show *--resource-group stateresourcegroup --name devoplstate2026*' 1

$global:mockRbacCalls = @()
$global:mockBlobAssigned = $true
& $bootstrap @parameters -BackendOnly
Assert-CallCount 'az role assignment create' 0
Assert-CallCount 'terraform ' 0

$global:mockRbacCalls = @()
$global:mockStateExists = $true
& $bootstrap @parameters -ResourceGroupName 'dev'
Assert-CallCount 'az role assignment create' 0
Assert-CallCount 'terraform state list *-state=*terraform.sub.dev.principal-id.tfstate' 1
Assert-CallCount 'terraform apply *-state=*terraform.sub.dev.principal-id.tfstate' 1

$global:mockRbacCalls = @()
$global:mockStateExists = $false
& $bootstrap @parameters -ResourceGroupName 'other'
Assert-CallCount 'terraform state list' 0
Assert-CallCount 'terraform apply *-state=*terraform.sub.other.principal-id.tfstate' 1

$global:mockRbacCalls = @()
$global:mockFailRoleLookup = $true
$failed = $false
try { & $bootstrap @parameters -BackendOnly } catch { $failed = $true }
if (-not $failed) { throw 'A failed role lookup must fail the script.' }
Assert-CallCount 'az role assignment create' 0

Write-Host 'RBAC bootstrap tests passed.'
