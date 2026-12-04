$script:KsOnWindows = ($PSVersionTable.PSEdition -eq 'Desktop') -or $IsWindows
$script:KsKitRoot = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($PSScriptRoot, '..', '..'))

function Resolve-KsPath {
    <#
      Resolves a path against the caller's PowerShell location (never the process working
      directory, which is often C:\Windows\System32), and only on the FileSystem provider.
    #>
    param([Parameter(Mandatory = $true)][string]$Path, [string]$What = 'path')
    if ([string]::IsNullOrWhiteSpace($Path)) { throw "$What is empty" }
    if ($Path.StartsWith('\\') -or $Path.StartsWith('//')) {
        throw "$What '$Path' is a network or WSL path. Use a local folder."
    }
    $provider = $null; $drive = $null
    $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path, [ref]$provider, [ref]$drive)
    if ($provider.Name -ne 'FileSystem') { throw "$What '$Path' is not a file-system path ($($provider.Name))" }
    return [System.IO.Path]::GetFullPath($resolved)
}

function Test-KsUnder {
    param([string]$Path, [string]$Root)
    if ([string]::IsNullOrEmpty($Root)) { return $false }
    $sep = [System.IO.Path]::DirectorySeparatorChar
    $r = [System.IO.Path]::GetFullPath($Root).TrimEnd($sep, '/')
    $p = $Path.TrimEnd($sep, '/')
    return ($p.Equals($r, [StringComparison]::OrdinalIgnoreCase) -or
            $p.StartsWith($r + $sep, [StringComparison]::OrdinalIgnoreCase))
}

function Get-KsProtectedRoots {
    if ($script:KsOnWindows) {
        return @($env:SystemRoot, $env:windir, $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramW6432, $env:ProgramData) |
            Where-Object { -not [string]::IsNullOrEmpty($_) }
    }
    return @('/bin', '/sbin', '/usr', '/etc', '/boot', '/dev', '/proc', '/sys', '/System', '/Library', '/private/etc', '/Applications')
}

function Assert-KsSafeOutputRoot {
    <# Refuses output locations where seeds (MFA keys, recovery token) must never land. #>
    param([Parameter(Mandatory = $true)][string]$FullPath)
    $sep = [System.IO.Path]::DirectorySeparatorChar
    $root = [System.IO.Path]::GetPathRoot($FullPath)
    if ($FullPath.TrimEnd($sep, '/') -eq $root.TrimEnd($sep, '/')) {
        throw "Output folder '$FullPath' is a drive root. Use a folder, e.g. the default under Documents."
    }
    foreach ($p in Get-KsProtectedRoots) {
        if (Test-KsUnder $FullPath $p) { throw "Output folder '$FullPath' is inside the system folder '$p'." }
    }
    if (Test-KsUnder $FullPath $script:KsKitRoot) {
        throw "Output folder '$FullPath' is inside the Seed Builder kit folder. Seeds hold MFA keys; keep them outside the kit."
    }
}

function Get-KsDefaultOutputRoot {
    $docs = [Environment]::GetFolderPath('MyDocuments')
    if ([string]::IsNullOrEmpty($docs)) { throw "No Documents folder for this account; pass -OutputPath." }
    return (Join-Path (Join-Path $docs 'Veeam Appliance Seed Builder') 'Seeds')
}

function Protect-KsFolder {
    <# Current user only, inherited by everything created inside. #>
    param([Parameter(Mandatory = $true)][string]$Path)
    if ($script:KsOnWindows) {
        $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
        $acl = New-Object System.Security.AccessControl.DirectorySecurity
        $acl.SetAccessRuleProtection($true, $false)
        $acl.SetOwner($me)
        $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule(
            $me, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
        Set-Acl -LiteralPath $Path -AclObject $acl
    } else {
        [System.IO.File]::SetUnixFileMode($Path, [System.IO.UnixFileMode]'UserRead, UserWrite, UserExecute')
    }
}

function New-KsRunFolder {
    <#
      Creates <OutputRoot>\<yyyyMMdd-HHmmss>-<name>\ with seeds\ and iso\ inside, restricted to the
      current user. Never reuses an existing folder.
    #>
    param(
        [string]$OutputPath,
        [Parameter(Mandatory = $true)][string]$Name,
        [datetime]$Timestamp = [datetime]::UtcNow
    )
    $root = if ([string]::IsNullOrWhiteSpace($OutputPath)) { Get-KsDefaultOutputRoot } else { Resolve-KsPath $OutputPath 'OutputPath' }
    Assert-KsSafeOutputRoot $root
    if ($Name -notmatch '^[A-Za-z0-9._-]{1,40}$') { throw "Run name '$Name' may only use letters, digits, '.', '_' and '-' (max 40)." }
    if (Test-Path -LiteralPath $root -PathType Leaf) { throw "Output folder '$root' is a file." }
    if (-not (Test-Path -LiteralPath $root)) { New-Item -ItemType Directory -Path $root -Force | Out-Null }

    $run = Join-Path $root ('{0}-{1}' -f $Timestamp.ToString('yyyyMMdd-HHmmss'), $Name)
    if (Test-Path -LiteralPath $run) { throw "Run folder '$run' already exists." }
    New-Item -ItemType Directory -Path $run | Out-Null
    Protect-KsFolder $run
    $seeds = Join-Path $run 'seeds'
    $iso = Join-Path $run 'iso'
    New-Item -ItemType Directory -Path $seeds | Out-Null
    New-Item -ItemType Directory -Path $iso | Out-Null
    return [pscustomobject]@{ Root = $root; Run = $run; Seeds = $seeds; Iso = $iso }
}
