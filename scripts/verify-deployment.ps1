param([Parameter(Mandatory = $true)][string]$Environment)

$ErrorActionPreference = 'Stop'
$root = Join-Path $PSScriptRoot '..\infrastructure'
$json = (& terraform "-chdir=$root" output -json | Out-String)
if ($LASTEXITCODE -ne 0) {
    throw "Unable to read Terraform outputs for $Environment."
}

$outputs = $json | ConvertFrom-Json -AsHashtable
foreach ($name in @('resource_group_name', 'vnet_id', 'subnet_ids', 'vm_id', 'storage_account_id')) {
    if (!$outputs.ContainsKey($name) -or $null -eq $outputs[$name].value) {
        throw "Terraform output '$name' is missing for $Environment."
    }
}

$json | Set-Content "deployment-$Environment-outputs.json" -Encoding utf8
Write-Output "Verified Terraform outputs for $Environment"
