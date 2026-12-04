@{
    RootModule           = 'Appliance.Seed.psm1'
    ModuleVersion        = '1.0.0'
    GUID                 = '6f0b5d8e-3c1a-4e7b-9a52-2d8f4c1e7a90'
    Author               = 'Veeam Appliance Seed Builder'
    Description          = 'Generates validated cloud-init seeds for Veeam 13.2 appliances from a fleet profile and manifest.'
    PowerShellVersion    = '5.1'
    CompatiblePSEditions = @('Desktop', 'Core')
    FunctionsToExport    = @('Import-ApplianceProfile', 'Import-ApplianceManifest', 'Import-ApplianceExistingMacs', 'Test-ApplianceFleet', 'ConvertTo-AppliancePasswordHash', 'New-ApplianceSeedIso', 'New-ApplianceSeeds', 'Test-ApplianceSeedRun', 'New-ApplianceProfileDocument', 'ConvertTo-ApplianceProfile', 'Export-ApplianceProfile', 'Test-AppliancePassword', 'ConvertTo-ApplianceManifest', 'Export-ApplianceManifest')
    CmdletsToExport      = @()
    VariablesToExport    = @()
    AliasesToExport      = @()
}
