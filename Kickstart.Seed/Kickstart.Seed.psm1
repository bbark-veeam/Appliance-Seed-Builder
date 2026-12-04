Set-StrictMode -Version 2.0

foreach ($folder in 'Private', 'Public') {
    foreach ($file in Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot $folder) -Filter '*.ps1' | Sort-Object Name) {
        . $file.FullName
    }
}

Export-ModuleMember -Function @(
    'Import-KickstartProfile',
    'Import-KickstartManifest',
    'Import-KickstartExistingMacs',
    'Test-KickstartFleet',
    'ConvertTo-KickstartPasswordHash',
    'New-KickstartSeedIso',
    'New-KickstartSeeds'
)
