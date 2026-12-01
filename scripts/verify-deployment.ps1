param([Parameter(Mandatory=$true)][string]$Environment)
terraform output -json | Out-File "deployment-$Environment-outputs.json" -Encoding utf8
Write-Output "Captured Terraform outputs for $Environment"
