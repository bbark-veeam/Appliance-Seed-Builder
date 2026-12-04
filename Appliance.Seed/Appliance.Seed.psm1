Set-StrictMode -Version 2.0

foreach ($folder in 'Private', 'Public') {
    foreach ($file in Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot $folder) -Filter '*.ps1' | Sort-Object Name) {
        . $file.FullName
    }
}

Export-ModuleMember -Function @(
    'Import-ApplianceProfile',
    'Import-ApplianceManifest',
    'Import-ApplianceExistingMacs',
    'Test-ApplianceFleet',
    'ConvertTo-AppliancePasswordHash',
    'New-ApplianceSeedIso',
    'New-ApplianceSeeds',
    'Test-ApplianceSeedRun',
    'New-ApplianceProfileDocument',
    'ConvertTo-ApplianceProfile',
    'Export-ApplianceProfile',
    'Test-AppliancePassword',
    'ConvertTo-ApplianceManifest',
    'Export-ApplianceManifest'
)
