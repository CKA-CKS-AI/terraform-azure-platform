param([Parameter(Mandatory=$true)][string]$Environment)
$tfvars = Join-Path $PSScriptRoot "..\environments\$Environment\terraform.tfvars"
if (!(Test-Path $tfvars)) { throw "Unknown environment: $Environment" }
$text = Get-Content -Raw $tfvars
if ($text -notmatch 'address_space') { throw "address_space is required" }
if ($Environment -eq 'dev' -and $text -notmatch '10\.10\.0\.0/16') { throw "Dev CIDR contract is invalid" }
if ($Environment -eq 'prod' -and $text -notmatch '10\.20\.0\.0/16') { throw "Prod CIDR contract is invalid" }
Write-Output "Contract valid: $Environment"
