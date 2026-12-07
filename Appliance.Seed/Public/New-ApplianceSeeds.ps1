function New-ApplianceSeeds {
    <#
    .SYNOPSIS
        Builds one cloud-init seed per appliance (Veeam 13.2+ VIA or VSA, stock ISO) from a fleet profile and a manifest.
    .DESCRIPTION
        Validates the profile, the manifest and the passwords before writing anything. Then creates a
        new run folder (current user only) under -OutputPath, default Documents\Veeam Appliance Seed Builder\Seeds:
            seeds\<hostname>\   user-data, meta-data, network-config, veeam-<proxy|vbr|em>-autoinstall.json
            iso\<hostname>-seed.iso
            secrets.json        shared MFA keys + recovery token (only when the profile needs them)
            run-report.txt, hosts.csv, dns-records.csv, New-DnsRecords.ps1
        Passwords are only ever written as sha512-crypt hashes, freshly salted per seed. A failed run
        removes its run folder.
    .EXAMPLE
        New-ApplianceSeeds -ProfilePath .\site1-repos.json -ManifestPath .\site1-repos.csv
    .EXAMPLE
        New-ApplianceSeeds -ApplianceProfile (New-ApplianceProfileDocument ...) -Manifest (ConvertTo-ApplianceManifest $rows)
    .EXAMPLE
        New-ApplianceSeeds -ProfilePath .\p.json -ManifestPath .\m.csv -ExistingMacsPath .\existing-macs.csv -SecretsPath .\earlier\secrets.json -CheckDns
    #>
    [CmdletBinding(DefaultParameterSetName = 'Files')]
    param(
        [Parameter(Mandatory = $true, ParameterSetName = 'Files')][string]$ProfilePath,
        [Parameter(Mandatory = $true, ParameterSetName = 'Files')][string]$ManifestPath,
        [Parameter(Mandatory = $true, ParameterSetName = 'Objects')]$ApplianceProfile,
        [Parameter(Mandatory = $true, ParameterSetName = 'Objects')]$Manifest,
        [string]$ExistingMacsPath,
        [string]$SecretsPath,
        [string]$OutputPath,
        [System.Security.SecureString]$VeeamAdminPassword,
        [System.Security.SecureString]$VeeamSoPassword,
        [switch]$CheckDns,
        [switch]$NoIso,
        [ValidateSet('Iso9660Joliet', 'Iso9660JolietUdf')][string]$FileSystem = 'Iso9660Joliet'
    )
    $ErrorActionPreference = 'Stop'

    if ($PSCmdlet.ParameterSetName -eq 'Files') {
        $prof = Import-ApplianceProfile $ProfilePath
        $manifest = Import-ApplianceManifest $ManifestPath
    } else {
        $prof = Resolve-KsProfileInput $ApplianceProfile
        $manifest = $Manifest
    }
    $existing = @()
    if ($ExistingMacsPath) { $existing = @(Import-ApplianceExistingMacs $ExistingMacsPath) }
    $fleet = Test-ApplianceFleet -Profile $prof -Manifest $manifest -ExistingMacs $existing
    if (-not $fleet.Valid) {
        throw ("The manifest has {0} problem(s); nothing was written:`n  - {1}" -f $fleet.Errors.Count, ($fleet.Errors -join "`n  - "))
    }
    if (-not $NoIso -and -not $script:KsOnWindows) { throw 'Building seed ISOs needs Windows (IMAPI2). Use -NoIso to write the seed folders only.' }
    $secrets = Get-KsRunSecrets -KsProfile $prof -Path $SecretsPath

    $adminPlain = Get-KsCheckedPassword -Account 'veeamadmin' -Secure $VeeamAdminPassword
    $soPlain = $null
    try {
        if ($prof.VeeamSo.IsEnabled) {
            $soPlain = Get-KsCheckedPassword -Account 'veeamso' -Secure $VeeamSoPassword
            if ($soPlain -ceq $adminPlain) { throw 'The veeamadmin and veeamso passwords must differ.' }
        } elseif ($VeeamSoPassword) {
            throw 'veeamso is disabled in the profile; do not pass -VeeamSoPassword.'
        }

        $warnings = New-Object System.Collections.Generic.List[string]
        foreach ($w in $fleet.Warnings) { $warnings.Add($w) }
        $dnsResults = $null
        $dnsServer = $prof.Network.Dns[0]
        if ($CheckDns) {
            $dnsResults = @(Test-KsDnsRecords -Hosts $fleet.Hosts -Server $dnsServer)
            foreach ($d in $dnsResults | Where-Object { $_.Status -eq 'MISSING' -or $_.Status -eq 'WRONG IP' }) {
                $warnings.Add("DNS: $($d.Fqdn) $($d.Status)$(if ($d.Found) { " ($($d.Found))" } else { '' }); expected $($d.Expected)")
            }
        }

        $built = [datetime]::UtcNow
        $stamp = $built.ToString('yyyyMMddTHHmmssZ')
        $folders = New-KsRunFolder -OutputPath $OutputPath -Name $prof.Name -Timestamp $built
        $ok = $false
        try {
            $hosts = New-Object System.Collections.Generic.List[object]
            $i = 0
            foreach ($h in $fleet.Hosts) {
                $i++
                Write-Progress -Activity 'Building seeds' -Status "$($h.Hostname) ($i of $(@($fleet.Hosts).Count))" -PercentComplete (100 * ($i - 1) / @($fleet.Hosts).Count)
                $adminHash = ConvertTo-KsSha512Crypt -Password $adminPlain -Salt (New-KsCryptSalt)
                $soHash = if ($soPlain) { ConvertTo-KsSha512Crypt -Password $soPlain -Salt (New-KsCryptSalt) } else { $null }
                $files = New-KsSeedFiles -KsProfile $prof -HostEntry $h -AdminHash $adminHash -SoHash $soHash -Secrets $secrets -Stamp $stamp
                $seedDir = Join-Path $folders.Seeds $h.Hostname
                New-Item -ItemType Directory -Path $seedDir | Out-Null
                foreach ($name in $files.Keys) { Write-KsTextFile -Path (Join-Path $seedDir $name) -Text $files[$name] }
                $seed = Test-KsSeedFolder $seedDir
                $isoName = $null
                if (-not $NoIso) {
                    $isoName = "$($h.Hostname)-seed.iso"
                    $isoPath = Join-Path $folders.Iso $isoName
                    Write-KsImapiIso -Seed $seed -OutputFile $isoPath -FileSystem $FileSystem
                    Protect-KsFile $isoPath
                    $null = Assert-KsSeedIso -IsoPath $isoPath -Seed $seed
                }
                $entry = $h | Select-Object *
                $entry | Add-Member -NotePropertyName IsoName -NotePropertyValue $isoName
                $entry | Add-Member -NotePropertyName SeedFolder -NotePropertyValue $seedDir
                $hosts.Add($entry)
            }
            Write-Progress -Activity 'Building seeds' -Completed

            $secretsFile = $null
            if ($secrets.VeeamAdminMfa -or $secrets.VeeamSoMfa -or $secrets.RecoveryToken) {
                $secretsFile = Join-Path $folders.Run 'secrets.json'
                Write-KsTextFile -Path $secretsFile -Text (ConvertTo-KsSecretsJson -Secrets $secrets -ProfileName $prof.Name -BuiltUtc $built.ToString('yyyy-MM-ddTHH:mm:ssZ'))
            }
            $zone = $prof.Network.DnsSuffix
            Write-KsTextFile -Path (Join-Path $folders.Run 'hosts.csv') -Text (ConvertTo-KsHostsCsv $hosts.ToArray())
            Write-KsTextFile -Path (Join-Path $folders.Run 'dns-records.csv') -Text (ConvertTo-KsDnsCsv -Hosts $hosts.ToArray() -Zone $zone)
            Write-KsTextFile -Path (Join-Path $folders.Run 'New-DnsRecords.ps1') -Text (ConvertTo-KsDnsScript -Hosts $hosts.ToArray() -Zone $zone)

            $run = [pscustomobject]@{
                Folder = $folders.Run; BuiltUtc = $built.ToString('yyyy-MM-dd HH:mm:ss')
                ModuleVersion = $MyInvocation.MyCommand.Module.Version
                Profile = $prof; ManifestSource = $manifest.Source; Hosts = $hosts.ToArray()
                Secrets = $secrets; SecretsFile = $secretsFile; MacsChecked = $fleet.MacsCheckedAgainstExisting
                DnsResults = $dnsResults; DnsServer = $dnsServer; Warnings = $warnings.ToArray()
            }
            $reportPath = Join-Path $folders.Run 'run-report.txt'
            Write-KsTextFile -Path $reportPath -Text (Format-KsRunReport $run)
            $ok = $true
        } finally {
            Write-Progress -Activity 'Building seeds' -Completed
            if (-not $ok) { Remove-Item -LiteralPath $folders.Run -Recurse -Force -ErrorAction SilentlyContinue }
        }
    } finally {
        $adminPlain = $null; $soPlain = $null
    }

    return [pscustomobject]@{
        RunFolder   = $folders.Run
        Report      = $reportPath
        SecretsFile = $secretsFile
        Hosts       = @($hosts | Select-Object VmName, Hostname, Cidr, Mac, MacSource, IsoName)
        Warnings    = $warnings.ToArray()
    }
}

function Get-KsCheckedPassword {
    <# Returns the plaintext of a policy-checked password, prompting (with confirmation) when none was passed. #>
    param([Parameter(Mandatory = $true)][string]$Account, [System.Security.SecureString]$Secure)
    if ($Secure) {
        $plain = ConvertFrom-KsSecureString $Secure
        $errs = Test-KsPasswordPolicy $plain
        if ($errs.Count -gt 0) { throw "$Account password does not meet the appliance policy; it needs: $($errs -join '; ')" }
        return $plain
    }
    for ($try = 1; $try -le 3; $try++) {
        $a = ConvertFrom-KsSecureString (Read-Host "$Account password" -AsSecureString)
        $errs = Test-KsPasswordPolicy $a
        if ($errs.Count -gt 0) { Write-Host "  needs: $($errs -join '; ')" -ForegroundColor Yellow; continue }
        $b = ConvertFrom-KsSecureString (Read-Host "Confirm $Account password" -AsSecureString)
        if ($a -cne $b) { Write-Host '  the passwords do not match' -ForegroundColor Yellow; continue }
        return $a
    }
    throw "No valid $Account password after 3 attempts."
}

function Resolve-KsProfileInput {
    <# Accepts a normalized profile, or a profile document (validated here). #>
    param([Parameter(Mandatory = $true)]$InputObject)
    if ($InputObject -is [System.Collections.IDictionary] -or $null -ne $InputObject.PSObject.Properties['schemaVersion']) {
        return (ConvertTo-ApplianceProfile -Document $InputObject)
    }
    foreach ($n in 'Name', 'Product', 'Role', 'Network', 'VeeamAdmin', 'VeeamSo') {
        if ($null -eq $InputObject.PSObject.Properties[$n]) { throw "Not a profile: missing '$n'. Pass Import-ApplianceProfile or New-ApplianceProfileDocument output." }
    }
    return $InputObject
}

function Test-ApplianceSeedRun {
    <#
    .SYNOPSIS
        Runs every check New-ApplianceSeeds makes before writing (profile, host list, existing MACs,
        reused secrets file), without building anything. Passwords are checked separately
        (Test-AppliancePassword).
    .DESCRIPTION
        Returns Valid, Errors, Warnings, Hosts (normalized, with the MAC each seed will use),
        MacsCheckedAgainstExisting and SecretsSource. Never throws for an input problem.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$ApplianceProfile,
        [Parameter(Mandatory = $true)]$Manifest,
        [string]$ExistingMacsPath,
        [string]$SecretsPath
    )
    $errors = New-Object System.Collections.Generic.List[string]
    $warnings = New-Object System.Collections.Generic.List[string]
    $result = { param($Hosts, [bool]$Checked, [string]$SecretsSource)
        [pscustomobject]@{
            Valid = ($errors.Count -eq 0); Errors = [string[]]$errors.ToArray(); Warnings = [string[]]$warnings.ToArray()
            Hosts = @($Hosts); MacsCheckedAgainstExisting = $Checked; SecretsSource = $SecretsSource
        }
    }
    $addThrown = { param($Message)
        $parts = @($Message -split "`n\s*- " | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if ($parts.Count -gt 1) { foreach ($x in $parts[1..($parts.Count - 1)]) { $errors.Add($x) } } else { $errors.Add($Message) }
    }

    try { $prof = Resolve-KsProfileInput $ApplianceProfile }
    catch { & $addThrown $_.Exception.Message; return (& $result @() $false $null) }

    $existing = @()
    if ($ExistingMacsPath) {
        try { $existing = @(Import-ApplianceExistingMacs $ExistingMacsPath) } catch { $errors.Add($_.Exception.Message) }
    }
    $fleet = Test-ApplianceFleet -Profile $prof -Manifest $Manifest -ExistingMacs $existing
    foreach ($x in $fleet.Errors) { $errors.Add($x) }
    foreach ($x in $fleet.Warnings) { $warnings.Add($x) }

    $secretsSource = 'generated'
    if ($SecretsPath) {
        try { $secretsSource = (Get-KsRunSecrets -KsProfile $prof -Path $SecretsPath).Source }
        catch { & $addThrown $_.Exception.Message; $secretsSource = $null }
    }
    return (& $result $fleet.Hosts ([bool]$fleet.MacsCheckedAgainstExisting) $secretsSource)
}
