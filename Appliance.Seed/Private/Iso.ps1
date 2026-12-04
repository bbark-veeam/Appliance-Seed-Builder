$script:KsSeedFiles = @('user-data', 'meta-data', 'network-config',
                        'veeam-proxy-autoinstall.json', 'veeam-vbr-autoinstall.json', 'veeam-em-autoinstall.json')
$script:KsImapiFs = @{ 'Iso9660Joliet' = 3; 'Iso9660JolietUdf' = 7 }

function Test-KsSeedFolder {
    <#
      Checks a seed folder holds only the files that belong on a cidata seed, each readable by
      cloud-init. Throws listing every problem; returns Path, Files and Warnings.
    #>
    param([Parameter(Mandatory = $true)][string]$Path)
    $src = Resolve-KsPath $Path 'Seed folder'
    if (-not (Test-Path -LiteralPath $src -PathType Container)) { throw "Seed folder not found: $src" }
    $errs = New-Object System.Collections.Generic.List[string]
    $warn = New-Object System.Collections.Generic.List[string]

    $items = @(Get-ChildItem -LiteralPath $src -Force)
    $dirs = @($items | Where-Object { $_.PSIsContainer })
    if ($dirs.Count -gt 0) { $errs.Add('sub-folders: ' + (($dirs | ForEach-Object Name) -join ', ')) }
    $files = @($items | Where-Object { -not $_.PSIsContainer })
    $extra = @($files | Where-Object { $script:KsSeedFiles -cnotcontains $_.Name })
    if ($extra.Count -gt 0) { $errs.Add('files that do not belong on a seed: ' + (($extra | ForEach-Object Name) -join ', ')) }
    $names = @($files | Where-Object { $script:KsSeedFiles -ccontains $_.Name } | ForEach-Object Name | Sort-Object)
    foreach ($req in 'user-data', 'meta-data') { if ($names -cnotcontains $req) { $errs.Add("missing $req") } }
    $auto = @($names | Where-Object { $_ -like 'veeam-*-autoinstall.json' })
    if ($auto.Count -gt 1) { $errs.Add('more than one autoinstall file: ' + ($auto -join ', ')) }

    $strict = New-Object System.Text.UTF8Encoding($false, $true)
    foreach ($n in $names) {
        $bytes = [System.IO.File]::ReadAllBytes((Join-Path $src $n))
        if ($bytes.Length -eq 0) { $errs.Add("$n is empty"); continue }
        if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $errs.Add("$n starts with a UTF-8 BOM"); continue }
        try { $text = $strict.GetString($bytes) } catch { $errs.Add("$n is not valid UTF-8"); continue }
        if ([Array]::IndexOf($bytes, [byte]13) -ge 0) { $warn.Add("$n has Windows (CRLF) line endings") }
        if ($n -eq 'user-data') {
            if (-not $text.StartsWith("#cloud-config`n") -and -not $text.StartsWith("#cloud-config`r`n")) { $errs.Add("user-data does not start with a '#cloud-config' line") }
            if ($text -match '"isPasswordCrypted"\s*:\s*false') { $errs.Add('user-data holds a plaintext password (isPasswordCrypted: false)') }
        }
        if ($n -like '*.json') {
            try { $null = $text | ConvertFrom-Json } catch { $errs.Add("$n is not valid JSON") }
        }
    }
    if ($errs.Count -gt 0) { throw ("Seed folder $src is not a valid seed:`n  - " + ($errs -join "`n  - ")) }
    return [pscustomobject]@{ Path = $src; Files = [string[]]$names; Warnings = [string[]]$warn.ToArray() }
}

function Read-KsIsoImage {
    <#
      Reads an ISO9660 image without mounting it: the primary and Joliet volume IDs, and the files
      in the Joliet root directory (name, size, SHA-256). Sub-directories are listed with IsDirectory.
    #>
    param([Parameter(Mandatory = $true)][string]$Path)
    $fs = [System.IO.File]::OpenRead($Path)
    try {
        $readSector = {
            param([long]$Lba, [int]$Count = 1)
            $buf = New-Object byte[] (2048 * $Count)
            $fs.Position = $Lba * 2048
            $got = 0
            while ($got -lt $buf.Length) {
                $n = $fs.Read($buf, $got, $buf.Length - $got)
                if ($n -le 0) { throw "ISO is truncated (sector $Lba)" }
                $got += $n
            }
            , $buf
        }
        $pvd = $null; $joliet = $null
        for ($s = 16; $s -lt 64; $s++) {
            $b = & $readSector $s
            if ([System.Text.Encoding]::ASCII.GetString($b, 1, 5) -ne 'CD001') { throw 'not an ISO9660 image (no CD001 descriptor)' }
            if ($b[0] -eq 255) { break }
            if ($b[0] -eq 1 -and -not $pvd) { $pvd = $b }
            if ($b[0] -eq 2 -and -not $joliet -and $b[88] -eq 0x25 -and $b[89] -eq 0x2F -and @(0x40, 0x43, 0x45) -contains $b[90]) { $joliet = $b }
        }
        if (-not $pvd) { throw 'ISO has no primary volume descriptor' }
        $result = [ordered]@{
            PrimaryVolumeId = [System.Text.Encoding]::ASCII.GetString($pvd, 40, 32).TrimEnd(' ', [char]0)
            JolietVolumeId  = $null
            Files           = @()
        }
        if (-not $joliet) { return [pscustomobject]$result }
        $result.JolietVolumeId = [System.Text.Encoding]::BigEndianUnicode.GetString($joliet, 40, 32).TrimEnd(' ', [char]0)

        $rootLba = [BitConverter]::ToUInt32($joliet, 158)
        $rootLen = [BitConverter]::ToUInt32($joliet, 166)
        if ($rootLen -eq 0 -or $rootLen -gt 1048576) { throw "Joliet root directory size $rootLen is not plausible" }
        $dir = & $readSector $rootLba ([int][Math]::Ceiling($rootLen / 2048.0))
        $files = New-Object System.Collections.Generic.List[object]
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try {
            $pos = 0
            while ($pos -lt $rootLen) {
                $len = $dir[$pos]
                if ($len -eq 0) { $pos = ([Math]::Floor($pos / 2048) + 1) * 2048; continue }
                if ($len -lt 34 -or $pos + $len -gt $dir.Length) { throw "malformed Joliet directory record at offset $pos" }
                $lba = [BitConverter]::ToUInt32($dir, $pos + 2)
                $size = [BitConverter]::ToUInt32($dir, $pos + 10)
                $flags = $dir[$pos + 25]
                $nameLen = $dir[$pos + 32]
                if (-not ($nameLen -eq 1 -and ($dir[$pos + 33] -eq 0 -or $dir[$pos + 33] -eq 1))) {
                    $name = [System.Text.Encoding]::BigEndianUnicode.GetString($dir, $pos + 33, $nameLen)
                    $name = $name -replace ';1$', ''
                    $isDir = (($flags -band 2) -ne 0)
                    $hash = $null
                    if (-not $isDir) {
                        if (($flags -band 0x80) -ne 0) { throw "Joliet entry '$name' spans multiple extents" }
                        [byte[]]$data = [byte[]]::new(0)
                        if ($size -gt 0) { $data = & $readSector $lba ([int][Math]::Ceiling($size / 2048.0)) }
                        $hash = [BitConverter]::ToString($sha.ComputeHash($data, 0, [int]$size)) -replace '-', ''
                    }
                    $files.Add([pscustomobject]@{ Name = $name; Size = [int64]$size; IsDirectory = $isDir; Sha256 = $hash })
                }
                $pos += $len
            }
        } finally { $sha.Dispose() }
        $result.Files = $files.ToArray()
        return [pscustomobject]$result
    } finally { $fs.Dispose() }
}

function Get-KsFileSha256 {
    param([string]$Path)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $fs = [System.IO.File]::OpenRead($Path)
    try { return [BitConverter]::ToString($sha.ComputeHash($fs)) -replace '-', '' }
    finally { $fs.Dispose(); $sha.Dispose() }
}

function Assert-KsSeedIso {
    <#
      Compares a built ISO with its seed folder: label cidata, the exact file names in the Joliet
      tree (what cloud-init reads without Rock Ridge), and identical content. Throws on any mismatch.
    #>
    param([Parameter(Mandatory = $true)][string]$IsoPath, [Parameter(Mandatory = $true)]$Seed)
    $img = Read-KsIsoImage $IsoPath
    $errs = New-Object System.Collections.Generic.List[string]
    if ($img.PrimaryVolumeId -ine 'cidata') { $errs.Add("primary volume id is '$($img.PrimaryVolumeId)', not CIDATA") }
    if ($null -eq $img.JolietVolumeId) { $errs.Add('no Joliet tree (file names would be 8.3-mangled)') }
    elseif ($img.JolietVolumeId -cne 'cidata') { $errs.Add("Joliet volume id is '$($img.JolietVolumeId)', not cidata") }
    else {
        $onIso = @($img.Files | ForEach-Object Name)
        foreach ($n in $Seed.Files) {
            $entry = @($img.Files | Where-Object { $_.Name -ceq $n })
            if ($entry.Count -eq 0) { $errs.Add("$n is missing (or renamed) on the ISO"); continue }
            if ($entry[0].Sha256 -ne (Get-KsFileSha256 (Join-Path $Seed.Path $n))) { $errs.Add("$n differs on the ISO") }
        }
        $added = @($onIso | Where-Object { $Seed.Files -cnotcontains $_ })
        if ($added.Count -gt 0) { $errs.Add('unexpected entries on the ISO: ' + ($added -join ', ')) }
    }
    if ($errs.Count -gt 0) { throw ("Seed ISO $IsoPath failed verification:`n  - " + ($errs -join "`n  - ")) }
    return $img
}

function Initialize-KsImapiWriter {
    if ('ApplianceSeed.ImapiStreamWriter' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
namespace ApplianceSeed {
    public static class ImapiStreamWriter {
        public static void Save(object comStream, string path, long totalBytes) {
            IStream stream = (IStream)comStream;
            byte[] buffer = new byte[65536];
            IntPtr read = Marshal.AllocHGlobal(4);
            try {
                using (FileStream fs = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None)) {
                    long left = totalBytes;
                    while (left > 0) {
                        int want = (int)Math.Min((long)buffer.Length, left);
                        Marshal.WriteInt32(read, 0);
                        stream.Read(buffer, want, read);
                        int got = Marshal.ReadInt32(read);
                        if (got <= 0) { throw new IOException("IMAPI2 image stream ended " + left + " bytes early"); }
                        fs.Write(buffer, 0, got);
                        left -= got;
                    }
                }
            } finally {
                Marshal.FreeHGlobal(read);
            }
        }
    }
}
'@
}

function Write-KsImapiIso {
    <# Builds the ISO from the seed folder with Windows IMAPI2. Never overwrites; removes a partial file on failure. #>
    param(
        [Parameter(Mandatory = $true)]$Seed,
        [Parameter(Mandatory = $true)][string]$OutputFile,
        [string]$FileSystem = 'Iso9660Joliet'
    )
    if (-not $script:KsOnWindows) { throw 'Building the seed ISO needs Windows (IMAPI2). The seed folder checks passed.' }
    Initialize-KsImapiWriter
    $fsi = $null; $image = $null; $done = $false
    try {
        $fsi = New-Object -ComObject IMAPI2FS.MsftFileSystemImage
        $fsi.FileSystemsToCreate = $script:KsImapiFs[$FileSystem]
        $fsi.VolumeName = 'cidata'
        $fsi.Root.AddTree($Seed.Path, $false)
        $image = $fsi.CreateResultImage()
        [ApplianceSeed.ImapiStreamWriter]::Save($image.ImageStream, $OutputFile, [int64]$image.BlockSize * [int64]$image.TotalBlocks)
        $done = $true
    } finally {
        if ($image) { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($image) }
        if ($fsi) { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($fsi) }
        if (-not $done -and (Test-Path -LiteralPath $OutputFile)) { Remove-Item -LiteralPath $OutputFile -Force -ErrorAction SilentlyContinue }
    }
}

function Protect-KsFile {
    <# Current user only, no inherited access. #>
    param([Parameter(Mandatory = $true)][string]$Path)
    if ($script:KsOnWindows) {
        $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
        $acl = New-Object System.Security.AccessControl.FileSecurity
        $acl.SetAccessRuleProtection($true, $false)
        $acl.SetOwner($me)
        $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($me, 'FullControl', 'Allow')))
        Set-Acl -LiteralPath $Path -AclObject $acl
    } else {
        [System.IO.File]::SetUnixFileMode($Path, [System.IO.UnixFileMode]'UserRead, UserWrite')
    }
}
