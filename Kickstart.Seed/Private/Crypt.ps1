$script:KsItoa64 = './0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz'
$script:KsCryptOrder = @(
    @(0, 21, 42), @(22, 43, 1), @(44, 2, 23), @(3, 24, 45), @(25, 46, 4), @(47, 5, 26),
    @(6, 27, 48), @(28, 49, 7), @(50, 8, 29), @(9, 30, 51), @(31, 52, 10), @(53, 11, 32),
    @(12, 33, 54), @(34, 55, 13), @(56, 14, 35), @(15, 36, 57), @(37, 58, 16), @(59, 17, 38),
    @(18, 39, 60), @(40, 61, 19), @(62, 20, 41)
)

function Get-KsRandomBytes {
    param([int]$Count)
    $bytes = New-Object byte[] $Count
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    return , $bytes
}

function Get-KsSha512 {
    param([System.Collections.Generic.List[byte]]$Data)
    $sha = [System.Security.Cryptography.SHA512]::Create()
    try { return , $sha.ComputeHash($Data.ToArray()) } finally { $sha.Dispose() }
}

function Get-KsRepeated {
    param([byte[]]$Block, [int]$Length)
    $out = New-Object byte[] $Length
    for ($i = 0; $i -lt $Length; $i++) { $out[$i] = $Block[$i % $Block.Length] }
    return , $out
}

function New-KsCryptSalt {
    $bytes = Get-KsRandomBytes 16
    $chars = foreach ($b in $bytes) { $script:KsItoa64[$b -band 63] }
    return -join $chars
}

function ConvertTo-KsSha512Crypt {
    <# sha512-crypt ($6$) per Drepper's specification, matching glibc crypt(3) and openssl passwd -6. #>
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Password,
        [Parameter(Mandatory = $true)][string]$Salt,
        [Nullable[int]]$Rounds = $null
    )
    $pw = [System.Text.Encoding]::UTF8.GetBytes($Password)
    $saltStr = if ($Salt.Length -gt 16) { $Salt.Substring(0, 16) } else { $Salt }
    $sb = [System.Text.Encoding]::ASCII.GetBytes($saltStr)
    $n = 5000
    if ($null -ne $Rounds) { $n = [Math]::Max(1000, [Math]::Min(999999999, [int]$Rounds)) }

    $d = New-Object 'System.Collections.Generic.List[byte]'
    $d.AddRange($pw); $d.AddRange($sb); $d.AddRange($pw)
    $b = Get-KsSha512 $d

    $a = New-Object 'System.Collections.Generic.List[byte]'
    $a.AddRange($pw); $a.AddRange($sb)
    $i = $pw.Length
    while ($i -gt 64) { $a.AddRange($b); $i -= 64 }
    for ($k = 0; $k -lt $i; $k++) { $a.Add($b[$k]) }
    $i = $pw.Length
    while ($i -gt 0) {
        if ($i -band 1) { $a.AddRange($b) } else { $a.AddRange($pw) }
        $i = $i -shr 1
    }
    $da = Get-KsSha512 $a

    $dpIn = New-Object 'System.Collections.Generic.List[byte]'
    for ($k = 0; $k -lt $pw.Length; $k++) { $dpIn.AddRange($pw) }
    $p = Get-KsRepeated (Get-KsSha512 $dpIn) $pw.Length

    $dsIn = New-Object 'System.Collections.Generic.List[byte]'
    for ($k = 0; $k -lt (16 + $da[0]); $k++) { $dsIn.AddRange($sb) }
    $s = Get-KsRepeated (Get-KsSha512 $dsIn) $sb.Length

    $sha = [System.Security.Cryptography.SHA512]::Create()
    try {
        $c = $da
        for ($r = 0; $r -lt $n; $r++) {
            $buf = New-Object 'System.Collections.Generic.List[byte]' 256
            if ($r -band 1) { $buf.AddRange($p) } else { $buf.AddRange($c) }
            if ($r % 3) { $buf.AddRange($s) }
            if ($r % 7) { $buf.AddRange($p) }
            if ($r -band 1) { $buf.AddRange($c) } else { $buf.AddRange($p) }
            $c = $sha.ComputeHash($buf.ToArray())
        }
    } finally { $sha.Dispose() }

    $enc = New-Object System.Text.StringBuilder
    foreach ($t in $script:KsCryptOrder) {
        $w = ([int]$c[$t[0]] -shl 16) -bor ([int]$c[$t[1]] -shl 8) -bor [int]$c[$t[2]]
        for ($k = 0; $k -lt 4; $k++) { [void]$enc.Append($script:KsItoa64[$w -band 63]); $w = $w -shr 6 }
    }
    $w = [int]$c[63]
    for ($k = 0; $k -lt 2; $k++) { [void]$enc.Append($script:KsItoa64[$w -band 63]); $w = $w -shr 6 }

    $head = '$6$'
    if ($null -ne $Rounds) { $head += "rounds=$n`$" }
    return $head + $saltStr + '$' + $enc.ToString()
}

function ConvertFrom-KsSecureString {
    param([System.Security.SecureString]$Secure)
    $ptr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
    try { return [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) }
    finally { [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
}

function New-KsBase32Key {
    $alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'
    $bytes = Get-KsRandomBytes 10
    $bits = 0; $value = 0
    $sb = New-Object System.Text.StringBuilder
    foreach ($byte in $bytes) {
        $value = (($value -shl 8) -bor $byte) -band 0xFFFF
        $bits += 8
        while ($bits -ge 5) {
            [void]$sb.Append($alphabet[($value -shr ($bits - 5)) -band 31])
            $bits -= 5
        }
    }
    return $sb.ToString()
}

function New-KsRecoveryToken { return [guid]::NewGuid().ToString().ToUpperInvariant() }
