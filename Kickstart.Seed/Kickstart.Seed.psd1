@{
    RootModule           = 'Kickstart.Seed.psm1'
    ModuleVersion        = '3.0.0'
    GUID                 = '6f0b5d8e-3c1a-4e7b-9a52-2d8f4c1e7a90'
    Author               = 'Veeam Appliance Kickstart'
    Description          = 'Generates validated cloud-init seeds for Veeam 13.2 appliances from a fleet profile and manifest.'
    PowerShellVersion    = '5.1'
    CompatiblePSEditions = @('Desktop', 'Core')
    FunctionsToExport    = @('Import-KickstartProfile', 'Import-KickstartManifest', 'Import-KickstartExistingMacs', 'Test-KickstartFleet', 'ConvertTo-KickstartPasswordHash', 'New-KickstartSeedIso', 'New-KickstartSeeds')
    CmdletsToExport      = @()
    VariablesToExport    = @()
    AliasesToExport      = @()
}
