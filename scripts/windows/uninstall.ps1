[CmdletBinding()]
param([switch]$NoElevation)
. (Join-Path $PSScriptRoot 'windows-bundle.ps1')
Invoke-TrackDeployment -Script $PSCommandPath -Uninstall -NoElevation:$NoElevation
