function New-KickstartSeedIso {
    <#
    .SYNOPSIS
        Builds a cloud-init seed ISO (label cidata) from one seed folder with Windows IMAPI2, then verifies it.
    .DESCRIPTION
        The seed folder may hold only user-data, meta-data, network-config and one
        veeam-*-autoinstall.json. The ISO is ISO9660 + Joliet, restricted to the current user, and
        is read back (without mounting) to check the label, the exact file names and their content.
        Refuses to write into system folders, the kit folder or the seed folder, and never
        overwrites unless -Force is given.
    .EXAMPLE
        New-KickstartSeedIso -Path .\seeds\repo-01 -OutputPath .\iso\repo-01-seed.iso
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$OutputPath,
        [ValidateSet('Iso9660Joliet', 'Iso9660JolietUdf')][string]$FileSystem = 'Iso9660Joliet',
        [switch]$Force
    )
    $seed = Test-KsSeedFolder $Path

    $out = Resolve-KsPath $OutputPath 'OutputPath'
    if ($out -notmatch '\.iso$') { throw "OutputPath '$out' must end in .iso" }
    if (Test-KsUnder $out $seed.Path) { throw "OutputPath '$out' is inside the seed folder" }
    $parent = Split-Path -Parent $out
    Assert-KsSafeOutputRoot $parent
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) { throw "Output folder '$parent' does not exist" }
    if (Test-Path -LiteralPath $out -PathType Container) { throw "OutputPath '$out' is a folder" }
    if (Test-Path -LiteralPath $out) {
        if (-not $Force) { throw "'$out' already exists (use -Force to replace it)" }
        Remove-Item -LiteralPath $out -Force
    }

    Write-KsImapiIso -Seed $seed -OutputFile $out -FileSystem $FileSystem
    try {
        Protect-KsFile $out
        $img = Assert-KsSeedIso -IsoPath $out -Seed $seed
    } catch {
        Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue
        throw
    }
    return [pscustomobject]@{
        Path            = $out
        Bytes           = (Get-Item -LiteralPath $out).Length
        FileSystem      = $FileSystem
        PrimaryVolumeId = $img.PrimaryVolumeId
        JolietVolumeId  = $img.JolietVolumeId
        Files           = $seed.Files
        Warnings        = $seed.Warnings
    }
}
