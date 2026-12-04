$script:KsVmwareOuis = @('00:50:56', '00:0c:29', '00:05:69', '00:1c:14')

function Test-KsPasswordPolicy {
    <# Returns the requirements the password fails; empty = passes the appliance policy. #>
    param([AllowNull()][AllowEmptyString()][string]$Password)
    $errs = New-Object System.Collections.Generic.List[string]
    if ($null -eq $Password) { $Password = '' }
    if ($Password.Length -lt 15) { $errs.Add('15+ characters') }
    if ($Password -cnotmatch '[A-Z]') { $errs.Add('an uppercase letter') }
    if ($Password -cnotmatch '[a-z]') { $errs.Add('a lowercase letter') }
    if ($Password -notmatch '[0-9]') { $errs.Add('a digit') }
    if ($Password -notmatch '[^A-Za-z0-9]') { $errs.Add('a special character') }
    $classOf = {
        param([char]$ch)
        if ("$ch" -cmatch '[A-Z]') { 'U' } elseif ("$ch" -cmatch '[a-z]') { 'L' }
        elseif ("$ch" -match '[0-9]') { 'D' } else { 'S' }
    }
    $classRun = 1; $identRun = 1
    for ($i = 1; $i -lt $Password.Length; $i++) {
        if ((& $classOf $Password[$i]) -eq (& $classOf $Password[$i - 1])) { $classRun++ } else { $classRun = 1 }
        if ($Password[$i] -ceq $Password[$i - 1]) { $identRun++ } else { $identRun = 1 }
        if ($classRun -gt 4) { $errs.Add('no more than 4 of the same class (upper/lower/digit/special) in a row'); break }
        if ($identRun -gt 3) { $errs.Add('no more than 3 identical characters in a row'); break }
    }
    return , $errs.ToArray()
}

function Test-KsBase32 { param([string]$Value) return ($Value -cmatch '^[A-Z2-7]{16}$') }

function Test-KsGuid {
    param([string]$Value)
    return ($Value -match '^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$')
}

function Test-KsHostname {
    param([string]$Value)
    return ($Value -match '^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$')
}

function Test-KsDnsName {
    param([string]$Value)
    if ([string]::IsNullOrEmpty($Value) -or $Value.Length -gt 253) { return $false }
    foreach ($label in $Value.Split('.')) { if (-not (Test-KsHostname $label)) { return $false } }
    return $true
}

function ConvertTo-KsIPv4 {
    <# Dotted-quad string -> UInt32, or $null. Rejects the short forms IPAddress.TryParse accepts. #>
    param([string]$Value)
    if ($Value -notmatch '^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$') { return $null }
    [uint32]$n = 0
    foreach ($g in 1..4) {
        $o = [int]$Matches[$g]
        if ($o -gt 255) { return $null }
        $n = [uint32](($n * 256) + $o)
    }
    return $n
}

function ConvertFrom-KsIPv4 {
    param([uint32]$Value)
    return '{0}.{1}.{2}.{3}' -f (($Value -shr 24) -band 255), (($Value -shr 16) -band 255), (($Value -shr 8) -band 255), ($Value -band 255)
}

function Get-KsSubnetMask {
    param([int]$PrefixLength)
    if ($PrefixLength -le 0) { return [uint32]0 }
    return [uint32]((([int64]4294967295) -shl (32 - $PrefixLength)) -band [int64]4294967295)
}

function ConvertTo-KsMac {
    <# Normalizes 00:50:56:.., 00-50-56-.., 005056.. to lower-case colon form, or returns $null. #>
    param([string]$Value)
    $hex = $Value -replace '[:\-\.]', ''
    if ($hex -notmatch '^[0-9A-Fa-f]{12}$') { return $null }
    $hex = $hex.ToLowerInvariant()
    return (0..5 | ForEach-Object { $hex.Substring($_ * 2, 2) }) -join ':'
}

function Test-KsUnicastMac {
    param([string]$Mac)
    if ($Mac -eq '00:00:00:00:00:00' -or $Mac -eq 'ff:ff:ff:ff:ff:ff') { return $false }
    return (([Convert]::ToInt32($Mac.Substring(0, 2), 16) -band 1) -eq 0)
}

function Test-KsVmwareMac {
    param([string]$Mac)
    foreach ($oui in $script:KsVmwareOuis) { if ($Mac.StartsWith($oui)) { return $true } }
    return $false
}

function Get-KsAssignedMac {
    <# 00:50:56 + the low 22 bits of the IPv4 address: VMware's manual range 00:50:56:00:00:00-3F:FF:FF. #>
    param([uint32]$IPv4)
    $low = $IPv4 -band 0x3FFFFF
    return '00:50:56:{0:x2}:{1:x2}:{2:x2}' -f (($low -shr 16) -band 0x3F), (($low -shr 8) -band 255), ($low -band 255)
}

function Test-KsManualVmwareMac {
    param([string]$Mac)
    if (-not $Mac.StartsWith('00:50:56:')) { return $false }
    return ([Convert]::ToInt32($Mac.Substring(9, 2), 16) -le 0x3F)
}

function Assert-KsKeys {
    <# Adds an error for every property of $Object not in $Allowed. #>
    param($Object, [string[]]$Allowed, [string]$Where, [System.Collections.Generic.List[string]]$Errors)
    if ($null -eq $Object) { return }
    foreach ($prop in @($Object.PSObject.Properties)) {
        $name = $prop.Name
        if ($Allowed -notcontains $name) { $Errors.Add("${Where}: unknown key '$name' (allowed: $($Allowed -join ', '))") }
    }
}

function Get-KsBool {
    param($Object, [string]$Name, [bool]$Default, [string]$Where, [System.Collections.Generic.List[string]]$Errors)
    if ($null -eq $Object -or $null -eq $Object.PSObject.Properties[$Name]) { return $Default }
    $v = $Object.$Name
    if ($v -is [bool]) { return $v }
    $Errors.Add("${Where}.${Name}: must be true or false (got '$v')")
    return $Default
}

function Get-KsProp {
    <# A property of a parsed JSON object, or $null when absent (safe under StrictMode). #>
    param($Object, [string]$Name)
    if ($null -eq $Object -or $Object -isnot [psobject]) { return $null }
    $p = $Object.PSObject.Properties[$Name]
    if ($null -eq $p) { return $null }
    return $p.Value
}
