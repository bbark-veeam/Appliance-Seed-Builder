function Import-KickstartManifest {
    <#
    .SYNOPSIS
        Reads a manifest CSV (one row per appliance): hostname, ip, and optional vm_name, gateway, dns, mac.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)
    $full = Resolve-KsPath $Path 'Manifest path'
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { throw "Manifest not found: $full" }
    $rows = @(Import-Csv -LiteralPath $full -Encoding UTF8)
    $header = (Get-Content -LiteralPath $full -TotalCount 1 -Encoding UTF8).TrimStart([char]0xFEFF)
    $cols = @($header.Split(',') | ForEach-Object { $_.Trim().Trim('"') })
    return [pscustomobject]@{ Source = $full; Columns = $cols; Rows = $rows }
}

function Test-KickstartFleet {
    <#
    .SYNOPSIS
        Validates a manifest against a profile before anything is written.
    .DESCRIPTION
        Per host: hostname, IPv4 address in its subnet, gateway inside the subnet, DNS servers, MAC.
        Fleet-wide: unique hostname, IP, MAC and VM name, and no MAC already listed in -ExistingMacs
        (from Import-KickstartExistingMacs). Returns Valid, Errors, Warnings and the normalized Hosts;
        any error fails the whole run.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Profile,
        [Parameter(Mandatory = $true)]$Manifest,
        [object[]]$ExistingMacs = @()
    )
    $errors = New-Object System.Collections.Generic.List[string]
    $warnings = New-Object System.Collections.Generic.List[string]
    $hosts = New-Object System.Collections.Generic.List[object]

    $allowedCols = @('vm_name', 'hostname', 'ip', 'gateway', 'dns', 'mac')
    foreach ($c in $Manifest.Columns) {
        if ($allowedCols -notcontains $c) { $errors.Add("manifest: unknown column '$c' (allowed: $($allowedCols -join ', '))") }
    }
    foreach ($c in 'hostname', 'ip') {
        if ($Manifest.Columns -notcontains $c) { $errors.Add("manifest: missing required column '$c'") }
    }
    if ($Profile.MacSource -eq 'manifest' -and $Manifest.Columns -notcontains 'mac') {
        $errors.Add("manifest: column 'mac' is required when profile.mac.source is 'manifest'")
    }

    $line = 1
    foreach ($row in $Manifest.Rows) {
        $line++
        $get = { param($n) if ($row.PSObject.Properties.Name -contains $n) { ([string]$row.$n).Trim() } else { '' } }
        $hn = & $get 'hostname'; $ipText = & $get 'ip'; $vm = & $get 'vm_name'
        $gwText = & $get 'gateway'; $dnsText = & $get 'dns'; $macText = & $get 'mac'
        if (-not ($hn -or $ipText -or $vm -or $gwText -or $dnsText -or $macText)) { continue }
        $at = "manifest line $line" + $(if ($hn) { " ($hn)" } else { '' })
        $bad = $errors.Count

        if (-not (Test-KsHostname $hn)) { $errors.Add("${at}: hostname '$hn' must be letters, digits and hyphens (1-63), not starting or ending with '-'") }
        $fqdn = $null
        if ($Profile.Network.DnsSuffix) {
            $fqdn = "$hn.$($Profile.Network.DnsSuffix)"
            if (-not (Test-KsDnsName $fqdn)) { $errors.Add("${at}: FQDN '$fqdn' is too long or invalid") }
        }
        if (-not $vm) { $vm = $hn }

        $prefix = $Profile.Network.PrefixLength
        $addrText = $ipText
        if ($ipText -match '^(.+)/(\d{1,2})$') { $addrText = $Matches[1]; $prefix = [int]$Matches[2] }
        $ip = ConvertTo-KsIPv4 $addrText
        $mask = Get-KsSubnetMask $prefix
        if ($null -eq $ip) { $errors.Add("${at}: ip '$ipText' is not an IPv4 address") }
        elseif ($prefix -lt 8 -or $prefix -gt 30) { $errors.Add("${at}: prefix /$prefix must be 8-30") }
        else {
            $inverse = [int64]4294967295 - [int64]$mask
            $hostBits = [int64]$ip -band $inverse
            if ($hostBits -eq 0 -or $hostBits -eq $inverse) {
                $errors.Add("${at}: $addrText is the network or broadcast address of /$prefix")
            }
        }

        $gwStr = if ($gwText) { $gwText } else { $Profile.Network.Gateway }
        $gw = if ($gwStr) { ConvertTo-KsIPv4 $gwStr } else { $null }
        if (-not $gwStr) { $errors.Add("${at}: no gateway (set profile.network.gateway or the gateway column)") }
        elseif ($null -eq $gw) { $errors.Add("${at}: gateway '$gwStr' is not an IPv4 address") }
        elseif ($null -ne $ip) {
            if (([int64]$gw -band [int64]$mask) -ne ([int64]$ip -band [int64]$mask)) { $errors.Add("${at}: gateway $gwStr is outside $addrText/$prefix") }
            if ($gw -eq $ip) { $errors.Add("${at}: gateway equals the host IP") }
        }

        $dns = @(if ($dnsText) { $dnsText.Split(';') | ForEach-Object { $_.Trim() } | Where-Object { $_ } } else { $Profile.Network.Dns })
        foreach ($d in $dns) { if ($null -eq (ConvertTo-KsIPv4 $d)) { $errors.Add("${at}: DNS server '$d' is not an IPv4 address") } }
        if ($dns.Count -eq 0) { $errors.Add("${at}: no DNS servers") }

        $mac = $null; $macSource = $null
        if ($macText) {
            $mac = ConvertTo-KsMac $macText
            if ($null -eq $mac) { $errors.Add("${at}: mac '$macText' is not 12 hex digits") }
            elseif (-not (Test-KsUnicastMac $mac)) { $errors.Add("${at}: mac $mac is multicast, broadcast or all-zero"); $mac = $null }
            else {
                $macSource = if ($Profile.MacSource -eq 'assign') { 'override' } else { 'manifest' }
                if (-not (Test-KsVmwareMac $mac)) { $warnings.Add("${at}: mac $mac is outside VMware's ranges; check it is the VM's adapter MAC") }
                elseif ($macSource -eq 'override' -and -not (Test-KsManualVmwareMac $mac)) {
                    $warnings.Add("${at}: override mac $mac is outside 00:50:56:00:00:00-3F:FF:FF; ESXi will not accept it as a Manual MAC")
                }
            }
        } elseif ($Profile.MacSource -eq 'assign') {
            if ($null -ne $ip) { $mac = Get-KsAssignedMac $ip; $macSource = 'derived' }
        } else {
            $errors.Add("${at}: mac is required (profile.mac.source is 'manifest')")
        }

        if ($errors.Count -eq $bad) {
            $hosts.Add([pscustomobject]@{
                Line = $line; VmName = $vm; Hostname = $hn; Fqdn = $fqdn
                Address = (ConvertFrom-KsIPv4 $ip); PrefixLength = $prefix; Cidr = "$(ConvertFrom-KsIPv4 $ip)/$prefix"
                Gateway = (ConvertFrom-KsIPv4 $gw); Dns = [string[]]$dns; Mac = $mac; MacSource = $macSource
            })
        }
    }

    if ($Manifest.Rows.Count -eq 0 -or ($hosts.Count -eq 0 -and $errors.Count -eq 0)) { $errors.Add("manifest: no appliances listed") }

    foreach ($field in @(@{ P = 'Hostname'; L = 'hostname' }, @{ P = 'Address'; L = 'IP' }, @{ P = 'Mac'; L = 'MAC' }, @{ P = 'VmName'; L = 'VM name' })) {
        $groups = $hosts | Where-Object { $_.($field.P) } | Group-Object -Property { ([string]$_.($field.P)).ToLowerInvariant() } | Where-Object { $_.Count -gt 1 }
        foreach ($g in $groups) {
            $errors.Add("fleet: duplicate $($field.L) '$($g.Group[0].($field.P))' on manifest lines $(($g.Group | ForEach-Object Line) -join ', ')")
        }
    }
    $existing = @{}
    foreach ($e in @($ExistingMacs)) { if ($e) { $existing[$e.Mac] = $e.Owner } }
    foreach ($h in $hosts) {
        if ($h.Mac -and $existing.ContainsKey($h.Mac)) {
            $owner = if ($existing[$h.Mac]) { " (in use by $($existing[$h.Mac]))" } else { '' }
            $errors.Add("manifest line $($h.Line) ($($h.Hostname)): MAC $($h.Mac) is already in use$owner. Put a free MAC in this row's mac column.")
        }
    }
    foreach ($h in $hosts) {
        if ($Profile.Network.Dns -contains $h.Address) { $errors.Add("manifest line $($h.Line) ($($h.Hostname)): IP $($h.Address) is a DNS server in the profile") }
    }

    return [pscustomobject]@{
        Valid    = ($errors.Count -eq 0)
        Errors   = [string[]]$errors.ToArray()
        Warnings = [string[]]$warnings.ToArray()
        Hosts    = $hosts.ToArray()
        MacsCheckedAgainstExisting = ($existing.Count -gt 0)
    }
}

function Import-KickstartExistingMacs {
    <#
    .SYNOPSIS
        Reads MAC addresses already in use, exported by the operator from their own hypervisor session.
    .DESCRIPTION
        Accepts a CSV with a MacAddress (or mac) column, e.g.
            Get-VM | Get-NetworkAdapter | Select-Object Parent, Name, MacAddress | Export-Csv existing-macs.csv
        or a text file with one MAC per line. Returns objects with Mac and Owner.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)
    $full = Resolve-KsPath $Path 'Existing-MACs path'
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { throw "Existing-MACs file not found: $full" }
    $lines = @(Get-Content -LiteralPath $full -Encoding UTF8 | Where-Object { $_.Trim() -and -not $_.StartsWith('#') })
    if ($lines.Count -eq 0) { throw "Existing-MACs file $full is empty" }
    $out = New-Object System.Collections.Generic.List[object]
    $bad = New-Object System.Collections.Generic.List[string]
    $first = $lines[0].TrimStart([char]0xFEFF)
    if ($first -match '(?i)(^|,|")(macaddress|mac)("|,|$)') {
        foreach ($r in @(Import-Csv -LiteralPath $full -Encoding UTF8)) {
            $col = @($r.PSObject.Properties.Name | Where-Object { $_ -match '^(?i)(macaddress|mac)$' })[0]
            $m = ConvertTo-KsMac ([string]$r.$col)
            $ownerParts = @('Parent', 'Name' | Where-Object { $r.PSObject.Properties.Name -contains $_ -and $r.$_ } | ForEach-Object { [string]$r.$_ })
            if ($m) { $out.Add([pscustomobject]@{ Mac = $m; Owner = ($ownerParts -join ' / ') }) } else { $bad.Add([string]$r.$col) }
        }
    } else {
        foreach ($l in $lines) {
            $m = ConvertTo-KsMac $l.Trim()
            if ($m) { $out.Add([pscustomobject]@{ Mac = $m; Owner = '' }) } else { $bad.Add($l.Trim()) }
        }
    }
    if ($bad.Count -gt 0) { throw ("Existing-MACs file $full has {0} unreadable entr(y/ies): {1}" -f $bad.Count, (($bad | Select-Object -First 5) -join ', ')) }
    return $out.ToArray()
}
