$script:KsAnswerPath = '/opt/veeam/hostmanager/veeamhostmanager-init.cfg'
$script:KsProducts = [ordered]@{
    via = [pscustomobject]@{ Autoinstall = 'veeam-proxy-autoinstall.json'; Iso = 'Veeam Infrastructure Appliance'; Short = 'VIA' }
    vbr = [pscustomobject]@{ Autoinstall = 'veeam-vbr-autoinstall.json'; Iso = 'Veeam Software Appliance'; Short = 'VSA, Backup & Replication server' }
    em  = [pscustomobject]@{ Autoinstall = 'veeam-em-autoinstall.json'; Iso = 'Veeam Software Appliance'; Short = 'VSA, Enterprise Manager' }
}
$script:KsCryptPattern = '^\$6\$(rounds=\d+\$)?[./0-9A-Za-z]{1,16}\$[./0-9A-Za-z]{86}$'

function Get-KsSecretNeeds {
    <# Which shared secrets the profile's answer file needs. #>
    param([Parameter(Mandatory = $true)]$KsProfile)
    return [pscustomobject]@{
        VeeamAdminMfa = (-not $KsProfile.VeeamAdmin.IsTempPassword)
        VeeamSoMfa    = ($KsProfile.VeeamSo.IsEnabled -and -not $KsProfile.VeeamSo.IsTempPassword)
        RecoveryToken = [bool]$KsProfile.VeeamSo.IsEnabled
    }
}

function Get-KsRunSecrets {
    <#
      Generates the run's MFA keys and recovery token, or loads them from an earlier run's
      secrets file so the new seeds match. Throws listing every problem with a loaded file.
    #>
    param([Parameter(Mandatory = $true)]$KsProfile, [string]$Path)
    $need = Get-KsSecretNeeds $KsProfile
    if ([string]::IsNullOrWhiteSpace($Path)) {
        $s = [pscustomobject]@{
            VeeamAdminMfa = $(if ($need.VeeamAdminMfa) { New-KsBase32Key } else { $null })
            VeeamSoMfa    = $(if ($need.VeeamSoMfa) { New-KsBase32Key } else { $null })
            RecoveryToken = $(if ($need.RecoveryToken) { New-KsRecoveryToken } else { $null })
            Source        = 'generated'
        }
        while ($s.VeeamAdminMfa -and $s.VeeamSoMfa -and $s.VeeamAdminMfa -eq $s.VeeamSoMfa) { $s.VeeamSoMfa = New-KsBase32Key }
        return $s
    }

    $full = Resolve-KsPath $Path 'Secrets path'
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { throw "Secrets file not found: $full" }
    try { $raw = Get-Content -LiteralPath $full -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { throw "Secrets file $full is not valid JSON" }
    $e = New-Object System.Collections.Generic.List[string]
    Assert-KsKeys $raw @('schemaVersion', 'note', 'profile', 'builtUtc', 'veeamadmin', 'veeamso') 'secrets' $e
    if ((Get-KsProp $raw 'schemaVersion') -ne 1) { $e.Add('secrets.schemaVersion: must be 1') }
    $rawAdmin = Get-KsProp $raw 'veeamadmin'
    $rawSo = Get-KsProp $raw 'veeamso'
    Assert-KsKeys $rawAdmin @('mfaSecretKey') 'secrets.veeamadmin' $e
    Assert-KsKeys $rawSo @('mfaSecretKey', 'recoveryToken') 'secrets.veeamso' $e

    $pick = {
        param($Obj, [string]$Name, [bool]$Needed, [string]$Label, [scriptblock]$Valid, [string]$Shape)
        $has = ($null -ne $Obj) -and ($null -ne $Obj.PSObject.Properties[$Name])
        if (-not $Needed) {
            if ($has) { $e.Add("secrets.${Label}: not used by this profile (remove it, or change the profile)") }
            return $null
        }
        if (-not $has) { $e.Add("secrets.${Label}: required by this profile"); return $null }
        $v = ([string](Get-KsProp $Obj $Name)).Trim()
        if (-not (& $Valid $v)) { $e.Add("secrets.${Label}: must be $Shape"); return $null }
        return $v
    }
    $adminKey = & $pick $rawAdmin 'mfaSecretKey' $need.VeeamAdminMfa 'veeamadmin.mfaSecretKey' { param($v) Test-KsBase32 $v } 'a 16-character Base32 key (A-Z, 2-7)'
    $soKey = & $pick $rawSo 'mfaSecretKey' $need.VeeamSoMfa 'veeamso.mfaSecretKey' { param($v) Test-KsBase32 $v } 'a 16-character Base32 key (A-Z, 2-7)'
    $token = & $pick $rawSo 'recoveryToken' $need.RecoveryToken 'veeamso.recoveryToken' { param($v) Test-KsGuid $v } 'a GUID'
    if ($adminKey -and $soKey -and $adminKey -eq $soKey) { $e.Add('secrets: veeamadmin and veeamso MFA keys must differ') }
    if ($e.Count -gt 0) { throw ("Secrets file $full has {0} problem(s):`n  - {1}" -f $e.Count, ($e -join "`n  - ")) }
    return [pscustomobject]@{
        VeeamAdminMfa = $adminKey; VeeamSoMfa = $soKey
        RecoveryToken = $(if ($token) { $token.ToUpperInvariant() } else { $null })
        Source = $full
    }
}

function ConvertTo-KsSecretsJson {
    param([Parameter(Mandatory = $true)]$Secrets, [string]$ProfileName, [string]$BuiltUtc)
    $doc = [ordered]@{
        schemaVersion = 1
        note          = 'SENSITIVE. MFA keys and recovery token shared by every seed in this run. Pass this file to New-ApplianceSeeds -SecretsPath to build matching seeds. Passwords are not stored.'
        profile       = $ProfileName
        builtUtc      = $BuiltUtc
    }
    if ($Secrets.VeeamAdminMfa) { $doc['veeamadmin'] = [ordered]@{ mfaSecretKey = $Secrets.VeeamAdminMfa } }
    $so = [ordered]@{}
    if ($Secrets.VeeamSoMfa) { $so['mfaSecretKey'] = $Secrets.VeeamSoMfa }
    if ($Secrets.RecoveryToken) { $so['recoveryToken'] = $Secrets.RecoveryToken }
    if ($so.Count -gt 0) { $doc['veeamso'] = $so }
    return (ConvertTo-KsJson $doc) + "`n"
}

function New-KsAnswerFile {
    <# The 13.2 JSON answer file (veeamhostmanager-init.cfg) for one appliance. Passwords must already be $6$ hashes. #>
    param(
        [Parameter(Mandatory = $true)]$KsProfile,
        [Parameter(Mandatory = $true)][string]$AdminHash,
        [string]$SoHash,
        [Parameter(Mandatory = $true)]$Secrets
    )
    if ($AdminHash -cnotmatch $script:KsCryptPattern) { throw 'veeamadmin password is not a sha512-crypt hash' }
    $cfg = [ordered]@{}
    if ($KsProfile.Product -eq 'via') { $cfg['applianceRole'] = [ordered]@{ role = $KsProfile.Role; iSCSI = [bool]$KsProfile.Iscsi } }
    if ($KsProfile.Ntp) {
        $ntp = [ordered]@{ servers = [string[]]$KsProfile.Ntp.Servers; runSync = [bool]$KsProfile.Ntp.RunSync }
        if (-not $KsProfile.Ntp.RunSync) { $ntp['strict'] = $false }
        $cfg['ntp'] = $ntp
    }
    $admin = [ordered]@{ password = $AdminHash; isPasswordCrypted = $true }
    if ($KsProfile.VeeamAdmin.IsTempPassword) { $admin['isTempPassword'] = $true }
    else { $admin['mfaSecretKey'] = $Secrets.VeeamAdminMfa }
    $admin['isMfaEnabled'] = [bool]$KsProfile.VeeamAdmin.IsMfaEnabled
    $cfg['veeamadmin'] = $admin

    if ($KsProfile.VeeamSo.IsEnabled) {
        if ($SoHash -cnotmatch $script:KsCryptPattern) { throw 'veeamso password is not a sha512-crypt hash' }
        $so = [ordered]@{ password = $SoHash; isPasswordCrypted = $true }
        if ($KsProfile.VeeamSo.IsTempPassword) { $so['isTempPassword'] = $true }
        else { $so['mfaSecretKey'] = $Secrets.VeeamSoMfa }
        $so['recoveryToken'] = $Secrets.RecoveryToken
        $cfg['veeamso'] = $so
    } else {
        $cfg['veeamso'] = [ordered]@{ isEnabled = $false }
    }
    return $cfg
}

function ConvertTo-KsUserData {
    <# #cloud-config with one write_files entry carrying the answer file; nothing else. #>
    param([Parameter(Mandatory = $true)][System.Collections.IDictionary]$Answer)
    $body = ConvertTo-KsJson $Answer
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append("#cloud-config`nwrite_files:`n  - path: $($script:KsAnswerPath)`n    permissions: '0600'`n    content: |`n")
    foreach ($line in $body.Split("`n")) { [void]$sb.Append("      $line`n") }
    $ud = $sb.ToString()
    Assert-KsUserDataSafe $ud
    return $ud
}

function Assert-KsUserDataSafe {
    <# Re-reads the answer file out of user-data; throws unless every password is a $6$ hash marked crypted. #>
    param([Parameter(Mandatory = $true)][string]$UserData)
    $marker = "    content: |`n"
    $at = $UserData.IndexOf($marker)
    if ($at -lt 0) { throw 'user-data has no answer file block' }
    $lines = $UserData.Substring($at + $marker.Length).TrimEnd("`n").Split("`n")
    foreach ($l in $lines) { if (-not $l.StartsWith('      ')) { throw 'user-data answer block is not indented consistently' } }
    try { $cfg = ($lines | ForEach-Object { $_.Substring(6) }) -join "`n" | ConvertFrom-Json }
    catch { throw 'user-data answer file is not valid JSON' }
    foreach ($acct in 'veeamadmin', 'veeamso') {
        $a = Get-KsProp $cfg $acct
        if ($null -eq $a) { if ($acct -eq 'veeamadmin') { throw 'answer file has no veeamadmin' } else { continue } }
        if ((Get-KsProp $a 'isEnabled') -eq $false) {
            if ($null -ne $a.PSObject.Properties['password']) { throw "$acct is disabled but carries a password" }
            continue
        }
        if ((Get-KsProp $a 'isPasswordCrypted') -ne $true) { throw "$acct password is not marked isPasswordCrypted: true" }
        if ([string](Get-KsProp $a 'password') -cnotmatch $script:KsCryptPattern) { throw "$acct password is not a sha512-crypt hash" }
    }
}

function ConvertTo-KsMetaData {
    param([Parameter(Mandatory = $true)][string]$Hostname, [Parameter(Mandatory = $true)][string]$Stamp)
    if (-not (Test-KsHostname $Hostname)) { throw "hostname '$Hostname' is not valid" }
    return "instance-id: $Hostname-$Stamp`nlocal-hostname: $Hostname`n"
}

function ConvertTo-KsNetworkConfig {
    <# netplan v2: one adapter matched by MAC, static address, default route, DNS servers. #>
    param([Parameter(Mandatory = $true)]$HostEntry)
    $mac = [string]$HostEntry.Mac
    if ($mac -cnotmatch '^[0-9a-f]{2}(:[0-9a-f]{2}){5}$') { throw "$($HostEntry.Hostname): MAC '$mac' is not normalized" }
    if ($null -eq (ConvertTo-KsIPv4 $HostEntry.Address) -or $HostEntry.PrefixLength -lt 8 -or $HostEntry.PrefixLength -gt 30) { throw "$($HostEntry.Hostname): address is not valid" }
    if ($null -eq (ConvertTo-KsIPv4 $HostEntry.Gateway)) { throw "$($HostEntry.Hostname): gateway is not valid" }
    $dns = @($HostEntry.Dns)
    if ($dns.Count -eq 0) { throw "$($HostEntry.Hostname): no DNS servers" }
    foreach ($d in $dns) { if ($null -eq (ConvertTo-KsIPv4 $d)) { throw "$($HostEntry.Hostname): DNS server '$d' is not valid" } }
    return ("version: 2`nethernets:`n  nic0:`n    match:`n      macaddress: `"$mac`"`n" +
            "    addresses: [$($HostEntry.Address)/$($HostEntry.PrefixLength)]`n" +
            "    routes:`n      - to: 0.0.0.0/0`n        via: $($HostEntry.Gateway)`n" +
            "    nameservers:`n      addresses: [$($dns -join ', ')]`n")
}

function ConvertTo-KsAutoinstall {
    param([Parameter(Mandatory = $true)]$KsProfile)
    $doc = [ordered]@{ install_mode = 'install' }
    if ($KsProfile.Product -eq 'via') { $doc['is_singledisk'] = [bool]$KsProfile.SingleDisk }
    return (ConvertTo-KsJson $doc) + "`n"
}

function Write-KsTextFile {
    <# UTF-8 without BOM, LF line endings, never overwrites. #>
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)
    $bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($Text.Replace("`r`n", "`n"))
    $fs = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
    try { $fs.Write($bytes, 0, $bytes.Length) } finally { $fs.Dispose() }
}

function New-KsSeedFiles {
    <# The seed file set for one host, as name -> text. #>
    param(
        [Parameter(Mandatory = $true)]$KsProfile,
        [Parameter(Mandatory = $true)]$HostEntry,
        [Parameter(Mandatory = $true)][string]$AdminHash,
        [string]$SoHash,
        [Parameter(Mandatory = $true)]$Secrets,
        [Parameter(Mandatory = $true)][string]$Stamp
    )
    $answer = New-KsAnswerFile -KsProfile $KsProfile -AdminHash $AdminHash -SoHash $SoHash -Secrets $Secrets
    $files = [ordered]@{}
    $files['user-data'] = ConvertTo-KsUserData $answer
    $files['meta-data'] = ConvertTo-KsMetaData -Hostname $HostEntry.Hostname -Stamp $Stamp
    $files['network-config'] = ConvertTo-KsNetworkConfig $HostEntry
    $files[$script:KsProducts[$KsProfile.Product].Autoinstall] = ConvertTo-KsAutoinstall $KsProfile
    return $files
}
