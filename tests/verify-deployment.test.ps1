$ErrorActionPreference = 'Stop'
$script = Join-Path $PSScriptRoot '..\scripts\verify-deployment.ps1'
$directory = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
New-Item -ItemType Directory -Path $directory | Out-Null
$originalLocation = Get-Location

function terraform {
    if ($global:MockFailure) {
        $global:LASTEXITCODE = 1
        return
    }
    if ($args[0] -notlike '*infrastructure' -or $args[1] -ne 'output' -or $args[2] -ne '-json') {
        throw 'Terraform must read outputs from the infrastructure root.'
    }
    $global:LASTEXITCODE = 0
    return $global:MockOutputs
}

try {
    Set-Location $directory
    $global:MockFailure = $false
    $global:MockOutputs = '{"resource_group_name":{"value":"rg"},"vnet_id":{"value":"vnet"},"subnet_ids":{"value":{"workload":"subnet"}},"vm_id":{"value":"vm"},"storage_account_id":{"value":"storage"}}'
    & $script -Environment dev
    if (!(Test-Path 'deployment-dev-outputs.json')) { throw 'Expected verified outputs file.' }
    Remove-Item -LiteralPath 'deployment-dev-outputs.json'

    foreach ($case in @('missing', 'failure')) {
        $global:MockFailure = $case -eq 'failure'
        $global:MockOutputs = '{}'
        $failed = $false
        try { & $script -Environment dev } catch { $failed = $true }
        if (!$failed -or (Test-Path 'deployment-dev-outputs.json')) {
            throw "Expected $case to fail without writing an outputs file."
        }
    }
    Write-Output 'Deployment output verification tests passed.'
}
finally {
    $outputPath = Join-Path $directory 'deployment-dev-outputs.json'
    if (Test-Path -LiteralPath $outputPath) {
        Remove-Item -LiteralPath $outputPath
    }
    Set-Location $originalLocation
    Remove-Item -LiteralPath $directory
}
