function ConvertTo-AppliancePasswordHash {
    <#
    .SYNOPSIS
        Checks a password against the appliance policy and returns it as a sha512-crypt ($6$) hash
        with a fresh random salt. The plaintext is never returned or written anywhere.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][System.Security.SecureString]$Password,
        [string]$Account = 'account'
    )
    $plain = ConvertFrom-KsSecureString $Password
    try {
        $errs = Test-KsPasswordPolicy $plain
        if ($errs.Count -gt 0) { throw "$Account password does not meet the appliance policy; it needs: $($errs -join '; ')" }
        return (ConvertTo-KsSha512Crypt -Password $plain -Salt (New-KsCryptSalt))
    } finally { $plain = $null }
}
