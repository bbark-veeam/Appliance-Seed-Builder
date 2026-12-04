$script:KsManifestColumns = @('vm_name', 'hostname', 'ip', 'gateway', 'dns', 'mac')

function ConvertTo-ApplianceManifest {
    <#
    .SYNOPSIS
        Turns host rows (hashtables or objects with vm_name, hostname, ip, gateway, dns, mac) into a
        manifest, as Import-ApplianceManifest returns for a CSV file.
    .DESCRIPTION
        Blank rows are kept so that "manifest line N" in validation messages is row N-1 of the input.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][Parameter(Mandatory = $true)][object[]]$Rows,
        [string]$Source = '(entered in the seed builder)'
    )
    $out = foreach ($r in $Rows) {
        $o = [ordered]@{}
        foreach ($c in $script:KsManifestColumns) {
            $v = if ($null -eq $r) { $null } elseif ($r -is [System.Collections.IDictionary]) { $r[$c] } else { Get-KsProp $r $c }
            $o[$c] = ([string]$v).Trim()
        }
        [pscustomobject]$o
    }
    return [pscustomobject]@{ Source = $Source; Columns = [string[]]$script:KsManifestColumns; Rows = @($out) }
}

function ConvertTo-KsCsvField {
    param([string]$Value)
    if ($Value -match '[",\r\n]' -or $Value -ne $Value.Trim()) { return '"' + $Value.Replace('"', '""') + '"' }
    return $Value
}

function Export-ApplianceManifest {
    <#
    .SYNOPSIS
        Saves host rows as a manifest CSV (blank rows dropped), readable by Import-ApplianceManifest and Excel.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][Parameter(Mandatory = $true)][object[]]$Rows,
        [Parameter(Mandatory = $true)][string]$Path
    )
    $full = Resolve-KsPath $Path 'Manifest path'
    if (-not $full.EndsWith('.csv', [StringComparison]::OrdinalIgnoreCase)) { throw "Manifest path '$full' must end in .csv" }
    $m = ConvertTo-ApplianceManifest -Rows $Rows
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add($script:KsManifestColumns -join ',')
    foreach ($r in $m.Rows) {
        $vals = @($script:KsManifestColumns | ForEach-Object { $r.$_ })
        if (-not (@($vals | Where-Object { $_ }).Count)) { continue }
        $lines.Add((@($vals | ForEach-Object { ConvertTo-KsCsvField $_ }) -join ','))
    }
    [System.IO.File]::WriteAllText($full, ($lines -join "`r`n") + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
    return $full
}
