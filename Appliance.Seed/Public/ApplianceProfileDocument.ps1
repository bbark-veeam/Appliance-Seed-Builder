function New-ApplianceProfileDocument {
    <#
    .SYNOPSIS
        Builds a fleet profile document (the JSON shape Import-ApplianceProfile reads) from settings.
    .DESCRIPTION
        Does not validate; pass the result to ConvertTo-ApplianceProfile or Export-ApplianceProfile.
        -Product via (default) needs -Role; vbr and em ignore -Role, -Iscsi and -SingleDisk.
        -Dns and -NtpServers accept several values per string, separated by commas, semicolons or spaces.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [ValidateSet('via', 'vbr', 'em')][string]$Product = 'via',
        [ValidateSet('vbproxy', 'veeam-lhr')][string]$Role = 'vbproxy',
        [bool]$Iscsi = $false,
        [bool]$SingleDisk = $false,
        [Parameter(Mandatory = $true)][int]$PrefixLength,
        [string]$Gateway,
        [string[]]$Dns = @(),
        [string]$DnsSuffix,
        [ValidateSet('assign', 'manifest')][string]$MacSource = 'assign',
        [string[]]$NtpServers = @(),
        [bool]$NtpRunSync = $true,
        [bool]$VeeamAdminMfa = $false,
        [bool]$VeeamAdminTemp = $false,
        [bool]$VeeamSoEnabled = $true,
        [bool]$VeeamSoTemp = $false
    )
    $split = { param([string[]]$Values) [string[]]@($Values | ForEach-Object { ([string]$_) -split '[,;\s]+' } | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }

    $net = [ordered]@{ prefixLength = $PrefixLength }
    if (-not [string]::IsNullOrWhiteSpace($Gateway)) { $net['gateway'] = $Gateway.Trim() }
    $net['dns'] = [string[]]@(& $split $Dns)
    if (-not [string]::IsNullOrWhiteSpace($DnsSuffix)) { $net['dnsSuffix'] = $DnsSuffix.Trim() }

    $doc = [ordered]@{ schemaVersion = 1; name = $Name.Trim(); product = $Product }
    if ($Product -eq 'via') { $doc['role'] = $Role; $doc['iscsi'] = $Iscsi; $doc['singleDisk'] = $SingleDisk }
    $doc['network'] = $net
    $doc['mac'] = [ordered]@{ source = $MacSource }
    $ntp = [string[]]@(& $split $NtpServers)
    if ($ntp.Count -gt 0) { $doc['ntp'] = [ordered]@{ servers = $ntp; runSync = $NtpRunSync } }
    $doc['veeamadmin'] = [ordered]@{ isMfaEnabled = $VeeamAdminMfa; isTempPassword = $VeeamAdminTemp }
    $doc['veeamso'] = if ($VeeamSoEnabled) { [ordered]@{ isEnabled = $true; isTempPassword = $VeeamSoTemp } } else { [ordered]@{ isEnabled = $false } }
    return $doc
}

function ConvertTo-ApplianceProfile {
    <#
    .SYNOPSIS
        Validates a profile document (from New-ApplianceProfileDocument) and returns the normalized
        profile, exactly as Import-ApplianceProfile would for the same content in a file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Document,
        [string]$Source = '(entered in the seed builder)'
    )
    $raw = if ($Document -is [System.Collections.IDictionary]) { (ConvertTo-KsJson $Document) | ConvertFrom-Json } else { $Document }
    return (ConvertTo-KsProfile -Raw $raw -Source $Source)
}

function Export-ApplianceProfile {
    <#
    .SYNOPSIS
        Validates a profile document and saves it as a profile JSON file (no passwords or keys).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Document,
        [Parameter(Mandatory = $true)][string]$Path
    )
    $full = Resolve-KsPath $Path 'Profile path'
    if (-not $full.EndsWith('.json', [StringComparison]::OrdinalIgnoreCase)) { throw "Profile path '$full' must end in .json" }
    $null = ConvertTo-ApplianceProfile -Document $Document -Source $full
    [System.IO.File]::WriteAllText($full, (ConvertTo-KsJson $Document) + "`n", (New-Object System.Text.UTF8Encoding($false)))
    return $full
}

function Test-AppliancePassword {
    <#
    .SYNOPSIS
        Checks a password against the appliance password policy. Returns the unmet requirements
        (empty when it passes). Nothing is stored.
    #>
    [CmdletBinding()]
    param([AllowEmptyString()][Parameter(Mandatory = $true)][string]$Password)
    return [string[]](Test-KsPasswordPolicy $Password)
}
