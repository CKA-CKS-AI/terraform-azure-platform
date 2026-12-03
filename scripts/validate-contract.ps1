param([Parameter(Mandatory=$true)][string]$Environment)
$tfvars = Join-Path $PSScriptRoot "..\environments\$Environment\terraform.tfvars"
if (!(Test-Path $tfvars)) { throw "Unknown environment: $Environment" }
$text = Get-Content -Raw $tfvars
if ($text -notmatch 'address_space') { throw "address_space is required" }
$contracts = @{
    dev  = @{ Vnet = '10.10.0.0/16'; Bastion = '10.10.3.0/26' }
    prod = @{ Vnet = '10.20.0.0/16'; Bastion = '10.20.3.0/26' }
}
$expected = $contracts[$Environment]
if ($null -eq $expected) { throw "Environment must be dev or prod." }
if ($text -notmatch [regex]::Escape($expected.Vnet)) { throw "$Environment VNet CIDR contract is invalid" }
if ($text -notmatch [regex]::Escape($expected.Bastion)) { throw "$Environment Bastion subnet CIDR contract is invalid" }
$vmLoginGroupObjectId = $env:TF_VAR_vm_login_group_object_id
if (![string]::IsNullOrWhiteSpace($vmLoginGroupObjectId) -and
    $vmLoginGroupObjectId -notmatch '^[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$') {
    throw "TF_VAR_vm_login_group_object_id must be a GUID when provided."
}
Write-Output "Contract valid: $Environment"
