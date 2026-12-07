function Import-ApplianceProfile {
    <#
    .SYNOPSIS
        Reads and validates a fleet profile (shared settings for every appliance in a run).
    .DESCRIPTION
        Unknown keys are refused at every level, as the appliance refuses unknown answer-file keys.
        Throws with every problem found; returns a normalized profile object.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)

    $full = Resolve-KsPath $Path 'Profile path'
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { throw "Profile not found: $full" }
    try { $raw = Get-Content -LiteralPath $full -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { throw "Profile $full is not valid JSON: $($_.Exception.Message)" }
    return (ConvertTo-KsProfile -Raw $raw -Source $full)
}

function ConvertTo-KsProfile {
    param($Raw, [string]$Source = '(profile)')
    $e = New-Object System.Collections.Generic.List[string]
    Assert-KsKeys $Raw @('schemaVersion', 'name', 'product', 'role', 'iscsi', 'singleDisk', 'network', 'mac', 'ntp', 'veeamadmin', 'veeamso') 'profile' $e

    if ((Get-KsProp $Raw 'schemaVersion') -ne 1) { $e.Add("profile.schemaVersion: must be 1") }
    $name = [string](Get-KsProp $Raw 'name')
    if ($name -notmatch '^[A-Za-z0-9._-]{1,40}$') { $e.Add("profile.name: letters, digits, '.', '_' and '-' only (max 40)") }

    $product = [string](Get-KsProp $Raw 'product')
    if ($script:KsProducts.Keys -notcontains $product) { $e.Add("profile.product: must be 'via', 'vbr' or 'em'") }

    $role = ''; $iscsi = $false; $singleDisk = $false
    if ($product -eq 'via') {
        $role = [string](Get-KsProp $Raw 'role')
        if (@('vbproxy', 'veeam-lhr') -notcontains $role) { $e.Add("profile.role: must be 'vbproxy' or 'veeam-lhr'") }
        $iscsi = Get-KsBool $Raw 'iscsi' $false 'profile' $e
        if ($iscsi -and $role -ne 'vbproxy') { $e.Add("profile.iscsi: only valid with role 'vbproxy'") }
        $singleDisk = Get-KsBool $Raw 'singleDisk' $false 'profile' $e
    } elseif ($product) {
        foreach ($k in 'role', 'iscsi', 'singleDisk') {
            if ($null -ne $Raw.PSObject.Properties[$k]) { $e.Add("profile.${k}: only valid with product 'via' (Veeam Infrastructure Appliance)") }
        }
    }

    $net = Get-KsProp $Raw 'network'
    $netOut = $null
    if ($null -eq $net) { $e.Add("profile.network: required") }
    else {
        Assert-KsKeys $net @('prefixLength', 'gateway', 'dns', 'dnsSuffix') 'profile.network' $e
        $prefix = 0
        if (-not [int]::TryParse([string](Get-KsProp $net 'prefixLength'), [ref]$prefix) -or $prefix -lt 8 -or $prefix -gt 30) {
            $e.Add("profile.network.prefixLength: must be 8-30")
        }
        $gw = [string](Get-KsProp $net 'gateway')
        if ($gw -and $null -eq (ConvertTo-KsIPv4 $gw)) { $e.Add("profile.network.gateway: '$gw' is not an IPv4 address") }
        $dns = @(Get-KsProp $net 'dns' | Where-Object { $_ })
        if ($dns.Count -eq 0) { $e.Add("profile.network.dns: at least one DNS server IP") }
        foreach ($d in $dns) { if ($null -eq (ConvertTo-KsIPv4 ([string]$d))) { $e.Add("profile.network.dns: '$d' is not an IPv4 address") } }
        $suffix = [string](Get-KsProp $net 'dnsSuffix')
        if ($suffix -and -not (Test-KsDnsName $suffix)) { $e.Add("profile.network.dnsSuffix: '$suffix' is not a DNS name") }
        $netOut = [pscustomobject]@{ PrefixLength = $prefix; Gateway = $gw; Dns = [string[]]$dns; DnsSuffix = $suffix }
    }

    $macSource = 'manifest'
    $macRaw = Get-KsProp $Raw 'mac'
    if ($null -ne $macRaw) {
        Assert-KsKeys $macRaw @('source') 'profile.mac' $e
        $macSource = [string](Get-KsProp $macRaw 'source')
        if (@('manifest', 'assign') -notcontains $macSource) { $e.Add("profile.mac.source: must be 'manifest' or 'assign'") }
    }

    $ntpOut = $null
    $ntpRaw = Get-KsProp $Raw 'ntp'
    if ($null -ne $ntpRaw) {
        Assert-KsKeys $ntpRaw @('servers', 'runSync') 'profile.ntp' $e
        $servers = @(Get-KsProp $ntpRaw 'servers' | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ })
        if ($servers.Count -eq 0) { $e.Add("profile.ntp.servers: at least one server") }
        foreach ($s in $servers) {
            if ($null -eq (ConvertTo-KsIPv4 $s) -and -not (Test-KsDnsName $s)) { $e.Add("profile.ntp.servers: '$s' is not an IP address or DNS name") }
        }
        $ntpOut = [pscustomobject]@{ Servers = [string[]]$servers; RunSync = (Get-KsBool $ntpRaw 'runSync' $true 'profile.ntp' $e) }
    }

    $adminRaw = Get-KsProp $Raw 'veeamadmin'
    $soRaw = Get-KsProp $Raw 'veeamso'
    Assert-KsKeys $adminRaw @('isMfaEnabled', 'isTempPassword') 'profile.veeamadmin' $e
    $admin = [pscustomobject]@{
        IsMfaEnabled   = Get-KsBool $adminRaw 'isMfaEnabled' $false 'profile.veeamadmin' $e
        IsTempPassword = Get-KsBool $adminRaw 'isTempPassword' $false 'profile.veeamadmin' $e
    }
    Assert-KsKeys $soRaw @('isEnabled', 'isTempPassword') 'profile.veeamso' $e
    $so = [pscustomobject]@{
        IsEnabled      = Get-KsBool $soRaw 'isEnabled' $true 'profile.veeamso' $e
        IsTempPassword = Get-KsBool $soRaw 'isTempPassword' $false 'profile.veeamso' $e
    }
    if ($role -eq 'veeam-lhr' -and -not $so.IsEnabled -and -not $admin.IsMfaEnabled) {
        $e.Add("profile: a hardened repository with veeamso disabled requires veeamadmin.isMfaEnabled = true")
    }

    if ($e.Count -gt 0) { throw ("Profile $Source has {0} problem(s):`n  - {1}" -f $e.Count, ($e -join "`n  - ")) }

    return [pscustomobject]@{
        Name = $name; Product = $product; Role = $role; Iscsi = $iscsi; SingleDisk = $singleDisk
        Network = $netOut; MacSource = $macSource; Ntp = $ntpOut; VeeamAdmin = $admin; VeeamSo = $so
        Source = $Source
    }
}
