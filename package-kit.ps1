#requires -Version 5.1
<#
.SYNOPSIS
    Builds the distributable zip from committed files only, by an explicit allowlist, plus a
    SHA-256 checksum file. Output goes to builds\ (git-ignored).
.EXAMPLE
    ./package-kit.ps1 -Label tester-preview
#>
[CmdletBinding()]
param([string]$Label)
$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath $PSScriptRoot

$allow = @('Appliance.Seed', 'SeedBuilder.ps1', 'Launch-SeedBuilder.cmd', 'VERSION', 'TESTER-GUIDE.md', 'CREDITS.md', 'README.md', 'LICENSE', 'DISCLAIMER.md', 'WHATS-NEW.md')

$dirty = @(git status --porcelain -- $allow)
if ($dirty.Count) { throw "Uncommitted changes in kit files; commit first:`n$($dirty -join "`n")" }
foreach ($p in $allow) { if (-not (git ls-files -- $p)) { throw "Not tracked by git: $p" } }

$version = (Get-Content -LiteralPath VERSION -TotalCount 1).Trim()
$name = "Veeam-Appliance-Seed-Builder-$version" + $(if ($Label) { "-$Label" } else { '' })
$commit = (git rev-parse --short HEAD).Trim()
$out = Join-Path $PSScriptRoot 'builds'
New-Item -ItemType Directory -Path $out -Force | Out-Null
$zip = Join-Path $out "$name.zip"
if (Test-Path -LiteralPath $zip) { throw "Already exists: $zip" }

$tz = $env:TZ
$env:TZ = 'UTC'
try { git archive --format=zip --prefix="$name/" -o $zip HEAD -- $allow }
finally { $env:TZ = $tz }
if ($LASTEXITCODE -ne 0) { throw 'git archive failed' }

Add-Type -AssemblyName System.IO.Compression.FileSystem
$z = [System.IO.Compression.ZipFile]::OpenRead($zip)
try {
    $entries = @($z.Entries | Where-Object { $_.Name } | ForEach-Object { $_.FullName.Substring($name.Length + 1) })
    $stray = @($entries | Where-Object { $e = $_; -not ($allow | Where-Object { $e -eq $_ -or $e.StartsWith("$_/") }) })
    if ($stray.Count) { throw "Unexpected files in the zip: $($stray -join ', ')" }
    $cmd = $z.GetEntry("$name/Launch-SeedBuilder.cmd")
    $r = New-Object System.IO.StreamReader($cmd.Open()); $text = $r.ReadToEnd(); $r.Dispose()
    if ($text -match "[^`r]`n") { throw 'Launch-SeedBuilder.cmd is not CRLF in the zip' }
} finally { $z.Dispose() }

$hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
[System.IO.File]::WriteAllText("$zip.sha256", "$hash  $name.zip`n")
[pscustomobject]@{ Zip = $zip; Sha256 = $hash; Commit = $commit; Files = $entries.Count }
