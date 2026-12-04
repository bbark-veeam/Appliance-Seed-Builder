# Creates the A records for this run. Dry run (-WhatIf) unless -Apply is given.
# Needs the DnsServer module (a Windows DNS server, or RSAT DNS tools).
param(
    [string]$ZoneName = 'corp.example.com',
    [string]$ComputerName,
    [switch]$Apply
)
$records = @(
    @{ Name = 'repo-01'; IPv4Address = '10.10.20.41' },
    @{ Name = 'repo-02'; IPv4Address = '10.10.20.42' },
    @{ Name = 'repo-03'; IPv4Address = '10.10.20.43' }
)
$common = @{ ZoneName = $ZoneName; WhatIf = (-not $Apply) }
if ($ComputerName) { $common.ComputerName = $ComputerName }
foreach ($r in $records) { Add-DnsServerResourceRecordA @common -Name $r.Name -IPv4Address $r.IPv4Address }
