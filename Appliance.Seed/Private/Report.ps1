function ConvertTo-KsCsvText {
    param([Parameter(Mandatory = $true)][object[]]$Rows)
    $csvArgs = @{}
    if ($PSVersionTable.PSEdition -eq 'Desktop') { $csvArgs.NoTypeInformation = $true }
    return ((@($Rows | ConvertTo-Csv @csvArgs) -join "`n") + "`n")
}

function ConvertTo-KsHostsCsv {
    param([Parameter(Mandatory = $true)][object[]]$Hosts)
    $rows = foreach ($h in $Hosts) {
        [pscustomobject][ordered]@{
            vm_name = $h.VmName; hostname = $h.Hostname; fqdn = [string]$h.Fqdn; ip = $h.Address
            prefix = $h.PrefixLength; gateway = $h.Gateway; dns = ($h.Dns -join ';')
            mac = $h.Mac; mac_source = $h.MacSource; seed_iso = [string]$h.IsoName
        }
    }
    return (ConvertTo-KsCsvText @($rows))
}

function ConvertTo-KsDnsCsv {
    param([Parameter(Mandatory = $true)][object[]]$Hosts, [string]$Zone)
    $rows = foreach ($h in $Hosts) {
        [pscustomobject][ordered]@{ hostname = $h.Hostname; zone = $Zone; fqdn = [string]$h.Fqdn; ip = $h.Address }
    }
    return (ConvertTo-KsCsvText @($rows))
}

function ConvertTo-KsDnsScript {
    <# A script the operator runs on a DNS server or with RSAT; dry run unless -Apply. #>
    param([Parameter(Mandatory = $true)][object[]]$Hosts, [string]$Zone)
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('# Creates the A records for this run. Dry run (-WhatIf) unless -Apply is given.')
    $lines.Add('# Needs the DnsServer module (a Windows DNS server, or RSAT DNS tools).')
    $lines.Add('param(')
    if ($Zone) { $lines.Add("    [string]`$ZoneName = '$Zone',") } else { $lines.Add('    [Parameter(Mandatory = $true)][string]$ZoneName,') }
    $lines.Add('    [string]$ComputerName,')
    $lines.Add('    [switch]$Apply')
    $lines.Add(')')
    $lines.Add('$records = @(')
    $items = @($Hosts | ForEach-Object { "    @{ Name = '$($_.Hostname)'; IPv4Address = '$($_.Address)' }" })
    for ($i = 0; $i -lt $items.Count; $i++) { $lines.Add($items[$i] + $(if ($i -lt $items.Count - 1) { ',' } else { '' })) }
    $lines.Add(')')
    $lines.Add('$common = @{ ZoneName = $ZoneName; WhatIf = (-not $Apply) }')
    $lines.Add('if ($ComputerName) { $common.ComputerName = $ComputerName }')
    $lines.Add('foreach ($r in $records) { Add-DnsServerResourceRecordA @common -Name $r.Name -IPv4Address $r.IPv4Address }')
    return (($lines -join "`n") + "`n")
}

function ConvertTo-KsPowerCliMacs {
    <# PowerCLI lines that set each VM's first adapter to the seed's MAC (VMs powered off). #>
    param([Parameter(Mandatory = $true)][object[]]$Hosts)
    $lines = foreach ($h in $Hosts) {
        $vm = $h.VmName.Replace("'", "''")
        "Get-VM -Name '$vm' | Get-NetworkAdapter | Select-Object -First 1 | Set-NetworkAdapter -MacAddress '$($h.Mac)' -Confirm:`$false"
    }
    return @($lines)
}

function Test-KsDnsRecords {
    <# Looks up each FQDN on the profile's first DNS server; returns one result per host. #>
    param([Parameter(Mandatory = $true)][object[]]$Hosts, [Parameter(Mandatory = $true)][string]$Server)
    $canResolve = [bool](Get-Command Resolve-DnsName -ErrorAction SilentlyContinue)
    foreach ($h in $Hosts) {
        $r = [pscustomobject]@{ Hostname = $h.Hostname; Fqdn = $h.Fqdn; Expected = $h.Address; Found = ''; Status = '' }
        if (-not $h.Fqdn) { $r.Status = 'skipped (no dnsSuffix in the profile)' }
        elseif (-not $canResolve) { $r.Status = 'not checked (Resolve-DnsName needs Windows)' }
        else {
            try {
                $found = @(Resolve-DnsName -Name $h.Fqdn -Type A -Server $Server -DnsOnly -QuickTimeout -ErrorAction Stop |
                    Where-Object { $_.Type -eq 'A' } | ForEach-Object { $_.IPAddress })
                $r.Found = ($found -join ', ')
                if ($found.Count -eq 0) { $r.Status = 'MISSING' }
                elseif ($found -contains $h.Address) { $r.Status = $(if ($found.Count -eq 1) { 'ok' } else { 'ok (plus other A records)' }) }
                else { $r.Status = 'WRONG IP' }
            } catch { $r.Status = 'MISSING' }
        }
        $r
    }
}

function Format-KsRunReport {
    param([Parameter(Mandatory = $true)]$Run)
    $p = $Run.Profile
    $L = New-Object System.Collections.Generic.List[string]
    $acct = {
        param([string]$Name, $A, [bool]$IsSo)
        if ($IsSo -and -not $A.IsEnabled) { return "  ${Name}: disabled (no password in the seeds)" }
        $mfa = if (-not $IsSo -and -not $A.IsMfaEnabled -and $A.IsTempPassword) { 'no MFA key in the seed' }
               elseif ($A.IsTempPassword) { 'no MFA key in the seed; enrolls MFA at first sign-in' }
               else { 'shared MFA key in secrets.json' }
        $temp = if ($A.IsTempPassword) { 'temporary (change forced at first sign-in)' } else { 'permanent' }
        $extra = if (-not $IsSo) { "; admin MFA $(if ($A.IsMfaEnabled) { 'on' } else { 'off' })" } else { '; recovery token in secrets.json' }
        return "  ${Name}: policy passed, stored only as a sha512-crypt hash with a fresh salt per seed; $temp; $mfa$extra"
    }

    $title = 'Veeam Appliance Seed Builder - seed run report'
    $L.Add($title)
    $L.Add('=' * $title.Length)
    $L.Add("Run:       $($Run.Folder)")
    $L.Add("Built:     $($Run.BuiltUtc) (UTC)   module $($Run.ModuleVersion)")
    $L.Add("Profile:   $($p.Name)  ($($p.Source))")
    $L.Add("Manifest:  $($Run.ManifestSource)")
    $prod = $script:KsProducts[$p.Product]
    $what = if ($p.Product -eq 'via') { "VIA, role $($p.Role)$(if ($p.Iscsi) { ' + iSCSI' } else { '' })" } else { $prod.Short }
    $L.Add("Appliance: $what, $(if ($p.SingleDisk) { 'single disk' } else { 'separate OS/data disks' }), install_mode install ($($prod.Autoinstall))")
    $L.Add("Hosts:     $(@($Run.Hosts).Count)")
    $L.Add("")
    $L.Add("Accounts")
    $L.Add((& $acct 'veeamadmin' $p.VeeamAdmin $false))
    $L.Add((& $acct 'veeamso' $p.VeeamSo $true))
    if ($Run.SecretsFile) {
        $L.Add("  Secrets file: $($Run.SecretsFile)  ($(if ($Run.Secrets.Source -eq 'generated') { 'generated by this run' } else { "reused from $($Run.Secrets.Source)" }))")
    } else { $L.Add("  Secrets file: none (no MFA keys or recovery token in these seeds)") }
    $L.Add("  This report holds no passwords, hashes or keys.")
    $L.Add("")
    $L.Add("Network")
    $L.Add("  NTP: $(if ($p.Ntp) { ($p.Ntp.Servers -join ', ') + $(if ($p.Ntp.RunSync) { ' (sync at first boot)' } else { ' (no sync at first boot)' }) } else { 'appliance default' })")
    $derived = @($Run.Hosts | Where-Object { $_.MacSource -eq 'derived' }).Count
    $override = @($Run.Hosts | Where-Object { $_.MacSource -eq 'override' }).Count
    $given = @($Run.Hosts).Count - $derived - $override
    $parts = @()
    if ($derived) { $parts += "$derived assigned by this tool from the IP (00:50:56 + low 22 bits)" }
    if ($override) { $parts += "$override set per host in the manifest (override)" }
    if ($given) { $parts += "$given taken from the manifest" }
    $L.Add("  MACs: $($parts -join '; ')")
    if ($derived) {
        if ($Run.MacsChecked) { $L.Add("  Assigned MACs were checked against the existing-MAC list you supplied: no conflicts.") }
        else { $L.Add("  Assigned MACs were NOT checked against existing VMs (no -ExistingMacsPath). Check for duplicates before power-on.") }
    }
    $L.Add("")
    $L.Add("Hosts")
    $fmt = '  {0,-20} {1,-20} {2,-18} {3,-15} {4,-17} {5,-8} {6}'
    $L.Add(($fmt -f 'VM', 'Hostname', 'IP', 'Gateway', 'MAC', 'MAC src', 'Seed ISO'))
    foreach ($h in $Run.Hosts) {
        $L.Add(($fmt -f $h.VmName, $h.Hostname, $h.Cidr, $h.Gateway, $h.Mac, $h.MacSource, $(if ($h.IsoName) { $h.IsoName } else { '(not built)' })))
    }
    $L.Add("")
    $L.Add("DNS")
    $L.Add("  A records for every host are in dns-records.csv; New-DnsRecords.ps1 creates them (dry run unless -Apply).")
    if ($Run.DnsResults) {
        $L.Add("  Pre-flight against $($Run.DnsServer):")
        foreach ($d in $Run.DnsResults) {
            $L.Add(("    {0,-40} {1}{2}" -f $(if ($d.Fqdn) { $d.Fqdn } else { $d.Hostname }), $d.Status, $(if ($d.Found -and $d.Status -ne 'ok') { " (found $($d.Found), expected $($d.Expected))" } else { '' })))
        }
    } else { $L.Add("  Not checked (run with -CheckDns to look them up). Create them BEFORE first boot: a missing record stalls first boot ~5-6 min.") }
    if (@($Run.Warnings).Count -gt 0) {
        $L.Add("")
        $L.Add("Warnings")
        foreach ($w in $Run.Warnings) { $L.Add("  - $w") }
    }
    $L.Add("")
    $L.Add("Next steps, per VM")
    $n = 1
    $L.Add("  $n. Create the DNS A record (see above)."); $n++
    if ($p.MacSource -eq 'assign') {
        $L.Add("  $n. With the VM powered off, set its network adapter's MAC to Manual with the MAC above. Optional PowerCLI, run in your own session:"); $n++
        foreach ($c in (ConvertTo-KsPowerCliMacs @($Run.Hosts))) { $L.Add("       $c") }
    } else {
        $L.Add("  $n. Check the MAC above matches the VM's network adapter (a wrong MAC = no IP)."); $n++
    }
    $L.Add("  $n. Attach the stock $($prod.Iso) ISO to CD drive 1 (boot from it) and the host's seed ISO to CD drive 2."); $n++
    $L.Add("  $n. Power on. The install runs unattended (no boot menu) and configures the appliance."); $n++
    $L.Add("  $n. After first boot completes: detach the seed ISO and DELETE it from the datastore.")
    $L.Add("")
    $L.Add("**The seeds hold the shared MFA keys and recovery token. Delete every seed ISO from the datastores, and this run folder (or at least seeds\ and iso\), once the appliances are deployed. Keep secrets.json only if you will build matching seeds again, somewhere access-controlled.**")
    return (($L -join "`n") + "`n")
}
