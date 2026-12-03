BeforeAll {
    $script:ModulePath = Join-Path (Join-Path $PSScriptRoot '..') 'Kickstart.Seed/Kickstart.Seed.psd1'
    Import-Module $script:ModulePath -Force
    $script:Examples = Join-Path (Join-Path $PSScriptRoot '..') 'Kickstart.Seed/examples'

    function New-TestProfile {
        param([hashtable]$Override = @{})
        $p = [ordered]@{
            schemaVersion = 1; name = 'test'; product = 'via'; role = 'veeam-lhr'; singleDisk = $false
            network = [ordered]@{ prefixLength = 24; gateway = '10.0.0.1'; dns = @('10.0.0.3'); dnsSuffix = 'lab.example' }
            mac = @{ source = 'manifest' }
            ntp = [ordered]@{ servers = @('ntp.example.com'); runSync = $false }
            veeamadmin = [ordered]@{ isMfaEnabled = $false; isTempPassword = $false }
            veeamso = [ordered]@{ isEnabled = $true; isTempPassword = $false }
        }
        foreach ($k in $Override.Keys) { $p[$k] = $Override[$k] }
        return ($p | ConvertTo-Json -Depth 5 | ConvertFrom-Json)
    }
    function New-TestManifest {
        param([string]$Csv)
        $rows = @($Csv | ConvertFrom-Csv)
        $cols = @(($Csv -split "`n")[0].Split(',') | ForEach-Object { $_.Trim() })
        return [pscustomobject]@{ Source = 'test'; Columns = $cols; Rows = $rows }
    }
}

Describe 'sha512-crypt' {
    It 'matches Drepper reference vector <Name>' -TestCases @(
        @{ Name = 'default rounds'; Pw = 'Hello world!'; Salt = 'saltstring'; Rounds = $null
           Want = '$6$saltstring$svn8UoSVapNtMuq1ukKS4tPQd8iKwSMHWjl/O817G3uBnIFNjnQJuesI68u4OTLiBFdcbYEdFCoEOfaS35inz1' }
        @{ Name = 'rounds=10000, long salt'; Pw = 'Hello world!'; Salt = 'saltstringsaltstring'; Rounds = 10000
           Want = '$6$rounds=10000$saltstringsaltst$OW1/O6BYHV6BcXZu8QVeXbDWra3Oeqh0sbHbbMCVNSnCM/UrjmM0Dp8vOuZeHBy/YTBmSK6H9qs/y3RnOaw5v.' }
    ) {
        InModuleScope Kickstart.Seed -Parameters @{ Pw = $Pw; Salt = $Salt; Rounds = $Rounds; Want = $Want } {
            ConvertTo-KsSha512Crypt -Password $Pw -Salt $Salt -Rounds $Rounds | Should -BeExactly $Want
        }
    }

    It 'agrees with the Python helper for <Name>' -TestCases @(
        @{ Name = 'a policy password'; Pw = 'Lab-Test-Passw0rd!x' }
        @{ Name = 'a backslash'; Pw = 'Back\slash-Passw0rd!' }
        @{ Name = 'a >64-byte password'; Pw = ('Aa1!' * 20) }
        @{ Name = 'non-ASCII'; Pw = 'Pässwörd-Ümlaut-9!' }
    ) {
        $py = Get-Command python3 -ErrorAction SilentlyContinue
        $helper = Join-Path (Join-Path $PSScriptRoot '..') 'internal/tools/make-test-seed.py'
        if (-not $py -or -not (Test-Path $helper)) { Set-ItResult -Skipped -Because 'python3 or the helper is not available'; return }
        $salt = 'Xy7./abcDEF01234'
        $code = "import base64,importlib.util,sys;s=importlib.util.spec_from_file_location('h',sys.argv[1]);m=importlib.util.module_from_spec(s);s.loader.exec_module(m);print(m.sha512_crypt(base64.b64decode(sys.argv[3]).decode('utf-8'),sys.argv[2]))"
        $b64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($Pw))
        $want = (& $py.Source -I -c $code $helper $salt $b64).Trim()
        InModuleScope Kickstart.Seed -Parameters @{ Pw = $Pw; Salt = $salt; Want = $want } {
            ConvertTo-KsSha512Crypt -Password $Pw -Salt $Salt | Should -BeExactly $Want
        }
    }

    It 'agrees with openssl passwd -6 when available' {
        $ossl = Get-Command openssl -ErrorAction SilentlyContinue
        $probe = if ($ossl) { 'x' | & $ossl.Source passwd -6 -salt abc -stdin 2>$null } else { $null }
        if (-not ($probe -like '$6$*')) { Set-ItResult -Skipped -Because 'this openssl has no passwd -6'; return }
        $pw = 'Lab-Test-Passw0rd!x'; $salt = 'Q9zr./AbCdEfGh12'
        $want = ($pw | & $ossl.Source passwd -6 -salt $salt -stdin).Trim()
        InModuleScope Kickstart.Seed -Parameters @{ Pw = $pw; Salt = $salt; Want = $want } {
            ConvertTo-KsSha512Crypt -Password $Pw -Salt $Salt | Should -BeExactly $Want
        }
    }

    It 'uses a fresh 16-character salt every time' {
        $ss = ConvertTo-SecureString 'Lab-Test-Passw0rd!x' -AsPlainText -Force
        $a = ConvertTo-KickstartPasswordHash -Password $ss
        $b = ConvertTo-KickstartPasswordHash -Password $ss
        $a | Should -Match '^\$6\$[./0-9A-Za-z]{16}\$[./0-9A-Za-z]{86}$'
        $a | Should -Not -Be $b
    }

    It 'refuses a password that fails the policy' {
        { ConvertTo-KickstartPasswordHash -Password (ConvertTo-SecureString 'short' -AsPlainText -Force) } |
            Should -Throw '*15+ characters*'
    }
}

Describe 'password policy' {
    It '<Pw> -> <Expect>' -TestCases @(
        @{ Pw = 'Lab-Test-Passw0rd!x'; Expect = 'pass' }
        @{ Pw = 'lab-test-passw0rd!x'; Expect = 'uppercase' }
        @{ Pw = 'LAB-TEST-PASSW0RD!X'; Expect = 'lowercase' }
        @{ Pw = 'Lab-Test-Password!x'; Expect = 'digit' }
        @{ Pw = 'LabTestPassw0rdXyz1'; Expect = 'special' }
        @{ Pw = 'Labtestx-Passw0rd!X'; Expect = 'same class' }
        @{ Pw = 'Laaaa-Test-Pw0rd!X'; Expect = 'identical' }
    ) {
        InModuleScope Kickstart.Seed -Parameters @{ Pw = $Pw; Expect = $Expect } {
            $errs = Test-KsPasswordPolicy $Pw
            if ($Expect -eq 'pass') { $errs.Count | Should -Be 0 } else { ($errs -join ';') | Should -BeLike "*$Expect*" }
        }
    }
}

Describe 'generated secrets' {
    It 'generates 16-character Base32 MFA keys and GUID recovery tokens' {
        InModuleScope Kickstart.Seed {
            1..20 | ForEach-Object { Test-KsBase32 (New-KsBase32Key) | Should -BeTrue }
            Test-KsGuid (New-KsRecoveryToken) | Should -BeTrue
            (New-KsBase32Key) | Should -Not -Be (New-KsBase32Key)
        }
    }
}

Describe 'MAC handling' {
    It 'normalizes <In>' -TestCases @(
        @{ In = '00:50:56:AB:CD:EF'; Out = '00:50:56:ab:cd:ef' }
        @{ In = '00-50-56-ab-cd-ef'; Out = '00:50:56:ab:cd:ef' }
        @{ In = '005056ABCDEF'; Out = '00:50:56:ab:cd:ef' }
        @{ In = '00:50:56:xx:cd:ef'; Out = $null }
    ) {
        InModuleScope Kickstart.Seed -Parameters @{ In = $In; Out = $Out } { ConvertTo-KsMac $In | Should -Be $Out }
    }
    It 'assigns MACs inside VMware''s manual range from the IP' {
        InModuleScope Kickstart.Seed {
            Get-KsAssignedMac (ConvertTo-KsIPv4 '10.0.0.74') | Should -Be '00:50:56:00:00:4a'
            $m = Get-KsAssignedMac (ConvertTo-KsIPv4 '255.255.255.254')
            Test-KsManualVmwareMac $m | Should -BeTrue
        }
    }
}

Describe 'profile' {
    It 'loads the shipped example' {
        $p = Import-KickstartProfile (Join-Path $script:Examples 'fleet-profile.example.json')
        $p.Role | Should -Be 'veeam-lhr'
        $p.MacSource | Should -Be 'assign'
    }
    It 'refuses <Case>' -TestCases @(
        @{ Case = 'an unknown top-level key'; Override = @{ password = 'x' }; Msg = "*unknown key 'password'*" }
        @{ Case = 'an unknown role'; Override = @{ role = 'repo' }; Msg = '*profile.role*' }
        @{ Case = 'iscsi on a hardened repo'; Override = @{ iscsi = $true }; Msg = '*iscsi*' }
        @{ Case = 'VSA (not yet)'; Override = @{ product = 'vbr' }; Msg = '*not supported yet*' }
        @{ Case = 'a string boolean'; Override = @{ singleDisk = 'false' }; Msg = '*true or false*' }
        @{ Case = 'hardened repo, veeamso off, no admin MFA'; Override = @{ veeamso = @{ isEnabled = $false } }; Msg = '*isMfaEnabled*' }
        @{ Case = 'an unknown account key'; Override = @{ veeamadmin = @{ isPasswordCrypted = $false } }; Msg = "*unknown key 'isPasswordCrypted'*" }
    ) {
        $raw = New-TestProfile $Override
        InModuleScope Kickstart.Seed -Parameters @{ Raw = $raw; Msg = $Msg } { { ConvertTo-KsProfile -Raw $Raw } | Should -Throw $Msg }
    }
}

Describe 'fleet validation' {
    BeforeAll {
        $script:Prof = InModuleScope Kickstart.Seed -Parameters @{ Raw = (New-TestProfile) } { ConvertTo-KsProfile -Raw $Raw }
    }
    It 'accepts a valid manifest and fills defaults from the profile' {
        $m = New-TestManifest "hostname,ip,mac`nlhr-01,10.0.0.71,00:50:56:00:00:71`nlhr-02,10.0.0.72/24,00-50-56-00-00-72"
        $r = Test-KickstartFleet $script:Prof $m
        $r.Valid | Should -BeTrue
        $r.Hosts.Count | Should -Be 2
        $r.Hosts[0].Gateway | Should -Be '10.0.0.1'
        $r.Hosts[1].Mac | Should -Be '00:50:56:00:00:72'
        $r.Hosts[0].Fqdn | Should -Be 'lhr-01.lab.example'
    }
    It 'reports <Case>' -TestCases @(
        @{ Case = 'a duplicate hostname'; Csv = "hostname,ip,mac`na,10.0.0.71,00:50:56:00:00:71`nA,10.0.0.72,00:50:56:00:00:72"; Msg = '*duplicate hostname*' }
        @{ Case = 'a duplicate IP'; Csv = "hostname,ip,mac`na,10.0.0.71,00:50:56:00:00:71`nb,10.0.0.71,00:50:56:00:00:72"; Msg = '*duplicate IP*' }
        @{ Case = 'a duplicate MAC'; Csv = "hostname,ip,mac`na,10.0.0.71,00:50:56:00:00:71`nb,10.0.0.72,00:50:56:00:00:71"; Msg = '*duplicate MAC*' }
        @{ Case = 'a gateway outside the subnet'; Csv = "hostname,ip,gateway,mac`na,10.0.0.71,10.0.1.1,00:50:56:00:00:71"; Msg = '*outside*' }
        @{ Case = 'the network address'; Csv = "hostname,ip,mac`na,10.0.0.0,00:50:56:00:00:71"; Msg = '*network or broadcast*' }
        @{ Case = 'a bad hostname'; Csv = "hostname,ip,mac`n-bad,10.0.0.71,00:50:56:00:00:71"; Msg = '*hostname*' }
        @{ Case = 'a missing MAC'; Csv = "hostname,ip,mac`na,10.0.0.71,"; Msg = '*mac is required*' }
        @{ Case = 'a multicast MAC'; Csv = "hostname,ip,mac`na,10.0.0.71,01:00:5e:00:00:01"; Msg = '*multicast*' }
        @{ Case = 'an unknown column'; Csv = "hostname,ip,mac,password`na,10.0.0.71,00:50:56:00:00:71,x"; Msg = "*unknown column 'password'*" }
        @{ Case = 'a short-form IP'; Csv = "hostname,ip,mac`na,10.71,00:50:56:00:00:71"; Msg = '*not an IPv4*' }
        @{ Case = 'an IP that is the DNS server'; Csv = "hostname,ip,mac`na,10.0.0.3,00:50:56:00:00:71"; Msg = '*DNS server in the profile*' }
    ) {
        $r = Test-KickstartFleet $script:Prof (New-TestManifest $Csv)
        $r.Valid | Should -BeFalse
        ($r.Errors -join "`n") | Should -BeLike $Msg
    }
    It 'warns on a non-VMware MAC' {
        $r = Test-KickstartFleet $script:Prof (New-TestManifest "hostname,ip,mac`na,10.0.0.71,52:54:00:12:34:56")
        $r.Valid | Should -BeTrue
        ($r.Warnings -join "`n") | Should -BeLike "*outside VMware*"
    }
    Context 'assign mode' {
        BeforeAll {
            $script:Assign = InModuleScope Kickstart.Seed -Parameters @{ Raw = (New-TestProfile @{ mac = @{ source = 'assign' } }) } { ConvertTo-KsProfile -Raw $Raw }
            $script:Tmp2 = Join-Path ([System.IO.Path]::GetTempPath()) ("ks-mac-" + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $script:Tmp2 | Out-Null
        }
        AfterAll { Remove-Item -LiteralPath $script:Tmp2 -Recurse -Force }

        It 'derives the MAC from the IP' {
            $h = (Test-KickstartFleet $script:Assign (New-TestManifest "hostname,ip`na,10.0.0.74")).Hosts[0]
            $h.Mac | Should -Be '00:50:56:00:00:4a'
            $h.MacSource | Should -Be 'derived'
        }
        It 'takes a mac column value as an override for that row only' {
            $r = Test-KickstartFleet $script:Assign (New-TestManifest "hostname,ip,mac`na,10.0.0.74,00:50:56:00:01:74`nb,10.0.0.75,")
            $r.Valid | Should -BeTrue
            $r.Hosts[0].Mac | Should -Be '00:50:56:00:01:74'; $r.Hosts[0].MacSource | Should -Be 'override'
            $r.Hosts[1].MacSource | Should -Be 'derived'
        }
        It 'warns when an override is outside the ESXi manual range' {
            $r = Test-KickstartFleet $script:Assign (New-TestManifest "hostname,ip,mac`na,10.0.0.74,00:50:56:80:00:01")
            ($r.Warnings -join "`n") | Should -BeLike '*will not accept it as a Manual MAC*'
        }
        It 'flags a derived MAC that is already in use (PowerCLI CSV export)' {
            $csv = Join-Path $script:Tmp2 'existing.csv'
            @('"Parent","Name","MacAddress"', '"old-vm","Network adapter 1","00:50:56:00:00:4A"') | Set-Content -LiteralPath $csv
            $existing = Import-KickstartExistingMacs $csv
            $r = Test-KickstartFleet $script:Assign (New-TestManifest "hostname,ip`na,10.0.0.74`nb,10.0.0.75") -ExistingMacs $existing
            $r.Valid | Should -BeFalse
            ($r.Errors -join "`n") | Should -BeLike '*00:50:56:00:00:4a is already in use (in use by old-vm / Network adapter 1)*'
            $r.MacsCheckedAgainstExisting | Should -BeTrue
        }
        It 'clears the conflict with an override' {
            $txt = Join-Path $script:Tmp2 'existing.txt'
            @('# exported', '00:50:56:00:00:4a') | Set-Content -LiteralPath $txt
            $r = Test-KickstartFleet $script:Assign (New-TestManifest "hostname,ip,mac`na,10.0.0.74,00:50:56:00:01:4a") -ExistingMacs (Import-KickstartExistingMacs $txt)
            $r.Valid | Should -BeTrue
        }
        It 'reports when no existing-MAC list was given' {
            (Test-KickstartFleet $script:Assign (New-TestManifest "hostname,ip`na,10.0.0.74")).MacsCheckedAgainstExisting | Should -BeFalse
        }
        It 'refuses an unreadable existing-MAC file' {
            $bad = Join-Path $script:Tmp2 'bad.txt'
            @('00:50:56:00:00:4a', 'not-a-mac') | Set-Content -LiteralPath $bad
            { Import-KickstartExistingMacs $bad } | Should -Throw '*unreadable*'
        }
    }
}

Describe 'output folders' {
    BeforeAll {
        $script:Tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("ks-test-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:Tmp | Out-Null
    }
    AfterAll { if ($script:Tmp -and (Test-Path $script:Tmp)) { Remove-Item -LiteralPath $script:Tmp -Recurse -Force } }

    It 'resolves relative paths from the PowerShell location, not the process directory' {
        $here = Join-Path $script:Tmp 'here'; New-Item -ItemType Directory -Path $here | Out-Null
        $saved = [Environment]::CurrentDirectory
        try {
            [Environment]::CurrentDirectory = [System.IO.Path]::GetTempPath()
            Push-Location $here
            try {
                $got = InModuleScope Kickstart.Seed { Resolve-KsPath 'out' }
                $got | Should -Be ([System.IO.Path]::GetFullPath((Join-Path $here 'out')))
            } finally { Pop-Location }
        } finally { [Environment]::CurrentDirectory = $saved }
    }
    It 'refuses <Case>' -TestCases @(
        @{ Case = 'a network path'; P = '\\server\share\seeds'; Msg = '*network or WSL*' }
        @{ Case = 'a WSL path'; P = '\\wsl.localhost\Ubuntu\home'; Msg = '*network or WSL*' }
        @{ Case = 'a non-file-system provider'; P = 'Env:\seeds'; Msg = '*not a file-system path*' }
    ) {
        InModuleScope Kickstart.Seed -Parameters @{ P = $P; Msg = $Msg } { { Resolve-KsPath $P } | Should -Throw $Msg }
    }
    It 'refuses a drive root, a system folder and the kit folder' {
        InModuleScope Kickstart.Seed {
            { Assert-KsSafeOutputRoot ([System.IO.Path]::GetPathRoot((Get-Location).ProviderPath)) } | Should -Throw '*drive root*'
            $sys = @(Get-KsProtectedRoots)[0]
            { Assert-KsSafeOutputRoot (Join-Path $sys 'seeds') } | Should -Throw '*system folder*'
            { Assert-KsSafeOutputRoot (Join-Path $script:KsKitRoot 'seeds') } | Should -Throw '*kit folder*'
        }
    }
    It 'creates a new, private run folder and never reuses one' {
        $t = [datetime]'2026-12-02T20:00:00Z'
        $f = InModuleScope Kickstart.Seed -Parameters @{ Root = $script:Tmp; T = $t } { New-KsRunFolder -OutputPath $Root -Name 'lab' -Timestamp $T }
        $f.Run | Should -BeLike '*20261202-*-lab'
        Test-Path $f.Seeds | Should -BeTrue
        Test-Path $f.Iso | Should -BeTrue
        $onWindows = ($PSVersionTable.PSEdition -eq 'Desktop') -or $IsWindows
        if ($onWindows) {
            $acl = Get-Acl -LiteralPath $f.Run
            $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
            $acl.AreAccessRulesProtected | Should -BeTrue
            $rules = @($acl.Access)
            $rules.Count | Should -Be 1
            $rules[0].IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]) | Should -Be $me
            $rules[0].FileSystemRights.ToString() | Should -BeLike '*FullControl*'
            @((Get-Acl -LiteralPath $f.Seeds).Access | Where-Object { $_.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]) -ne $me }).Count | Should -Be 0
        } else {
            [System.IO.File]::GetUnixFileMode($f.Run) | Should -Be ([System.IO.UnixFileMode]'UserRead, UserWrite, UserExecute')
        }
        { InModuleScope Kickstart.Seed -Parameters @{ Root = $script:Tmp; T = $t } { New-KsRunFolder -OutputPath $Root -Name 'lab' -Timestamp $T } } |
            Should -Throw '*already exists*'
    }
}

BeforeDiscovery {
    $script:OnWindowsHost = ($PSVersionTable.PSEdition -eq 'Desktop') -or $IsWindows
    $script:RefIsoTool = if (Get-Command xorriso -ErrorAction SilentlyContinue) { 'xorriso' }
                         elseif (Get-Command hdiutil -ErrorAction SilentlyContinue) { 'hdiutil' } else { $null }
}

Describe 'seed ISO' {
    BeforeAll {
        $script:IsoTmp = Join-Path ([System.IO.Path]::GetTempPath()) ("ks-iso-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:IsoTmp | Out-Null
        $script:Utf8 = New-Object System.Text.UTF8Encoding($false)
        function New-TestSeed {
            param([string]$Name, [hashtable]$Files = @{})
            $d = Join-Path $script:IsoTmp $Name
            New-Item -ItemType Directory -Path $d | Out-Null
            $all = [ordered]@{
                'user-data'                    = "#cloud-config`nwrite_files: []`n"
                'meta-data'                    = "instance-id: $Name-1`nlocal-hostname: $Name`n"
                'veeam-proxy-autoinstall.json' = '{"install_mode":"veeam-lhr","is_singledisk":false}'
            }
            foreach ($k in $Files.Keys) { $all[$k] = $Files[$k] }
            foreach ($k in $all.Keys) {
                if ($null -eq $all[$k]) { continue }
                if ($all[$k] -is [byte[]]) { $bytes = $all[$k] } else { $bytes = $script:Utf8.GetBytes([string]$all[$k]) }
                [System.IO.File]::WriteAllBytes((Join-Path $d $k), $bytes)
            }
            return $d
        }
        function New-RefIso {
            param([string]$Src, [string]$Out, [switch]$NoJoliet, [string]$Label = 'cidata')
            $tool = if (Get-Command xorriso -ErrorAction SilentlyContinue) { 'xorriso' } else { 'hdiutil' }
            if ($tool -eq 'xorriso') {
                $a = @('-as', 'mkisofs', '-quiet', '-V', $Label, '-o', $Out)
                if (-not $NoJoliet) { $a += '-J' }
                & xorriso @($a + $Src) 2>$null | Out-Null
            } else {
                $a = @('makehybrid', '-quiet', '-iso', '-default-volume-name', $Label, '-o', $Out)
                if (-not $NoJoliet) { $a += '-joliet' }
                & hdiutil @($a + $Src) | Out-Null
            }
            if (-not (Test-Path -LiteralPath $Out)) { throw "reference ISO was not built by $tool" }
        }
    }
    AfterAll { if ($script:IsoTmp -and (Test-Path $script:IsoTmp)) { Remove-Item -LiteralPath $script:IsoTmp -Recurse -Force } }

    It 'accepts a valid seed folder' {
        $d = New-TestSeed 'ok'
        $s = InModuleScope Kickstart.Seed -Parameters @{ D = $d } { Test-KsSeedFolder $D }
        $s.Files | Should -Be @('meta-data', 'user-data', 'veeam-proxy-autoinstall.json')
        $s.Warnings.Count | Should -Be 0
    }
    It 'refuses a seed folder with <Case>' -TestCases @(
        @{ Case = 'a secrets file'; Files = @{ 'secrets.json' = '{}' }; Msg = '*do not belong*secrets.json*' }
        @{ Case = 'a wrongly-cased name'; Files = @{ 'User-Data' = "#cloud-config`n" }; Msg = '*do not belong*User-Data*' }
        @{ Case = 'no meta-data'; Files = @{ 'meta-data' = $null }; Msg = '*missing meta-data*' }
        @{ Case = 'a BOM'; Files = @{ 'meta-data' = [byte[]](0xEF, 0xBB, 0xBF, 0x61) }; Msg = '*meta-data starts with a UTF-8 BOM*' }
        @{ Case = 'invalid UTF-8'; Files = @{ 'meta-data' = [byte[]](0x61, 0xFF, 0x62) }; Msg = '*meta-data is not valid UTF-8*' }
        @{ Case = 'an empty file'; Files = @{ 'meta-data' = '' }; Msg = '*meta-data is empty*' }
        @{ Case = 'no #cloud-config line'; Files = @{ 'user-data' = "write_files: []`n" }; Msg = "*#cloud-config*" }
        @{ Case = 'a plaintext password'; Files = @{ 'user-data' = "#cloud-config`n# `"isPasswordCrypted`": false`n" }; Msg = '*plaintext password*' }
        @{ Case = 'two autoinstall files'; Files = @{ 'veeam-vbr-autoinstall.json' = '{}' }; Msg = '*more than one autoinstall*' }
        @{ Case = 'invalid autoinstall JSON'; Files = @{ 'veeam-proxy-autoinstall.json' = '{nope' }; Msg = '*not valid JSON*' }
    ) {
        $d = New-TestSeed ('bad-' + [guid]::NewGuid().ToString('N').Substring(0, 8)) $Files
        InModuleScope Kickstart.Seed -Parameters @{ D = $d; Msg = $Msg } { { Test-KsSeedFolder $D } | Should -Throw $Msg }
    }
    It 'refuses a seed folder with a sub-folder' {
        $d = New-TestSeed 'subdir'
        New-Item -ItemType Directory -Path (Join-Path $d 'extra') | Out-Null
        InModuleScope Kickstart.Seed -Parameters @{ D = $d } { { Test-KsSeedFolder $D } | Should -Throw '*sub-folders*extra*' }
    }
    It 'warns on CRLF line endings' {
        $d = New-TestSeed 'crlf' @{ 'meta-data' = "instance-id: x`r`nlocal-hostname: x`r`n" }
        $s = InModuleScope Kickstart.Seed -Parameters @{ D = $d } { Test-KsSeedFolder $D }
        $s.Warnings | Should -BeLike '*meta-data*CRLF*'
    }

    Context 'reading back an ISO (reference image)' -Skip:(-not $RefIsoTool) {
        It 'verifies the label, names and content of a matching image' {
            $d = New-TestSeed 'ref-ok'
            $iso = Join-Path $script:IsoTmp 'ref-ok.iso'
            New-RefIso $d $iso
            $img = InModuleScope Kickstart.Seed -Parameters @{ D = $d; I = $iso } { Assert-KsSeedIso -IsoPath $I -Seed (Test-KsSeedFolder $D) }
            $img.JolietVolumeId | Should -BeExactly 'cidata'
            @($img.Files | ForEach-Object Name) | Should -Be @('meta-data', 'user-data', 'veeam-proxy-autoinstall.json')
        }
        It 'fails when a file changed after the build' {
            $d = New-TestSeed 'ref-changed'
            $iso = Join-Path $script:IsoTmp 'ref-changed.iso'
            New-RefIso $d $iso
            [System.IO.File]::WriteAllText((Join-Path $d 'meta-data'), "instance-id: other`nlocal-hostname: x`n")
            InModuleScope Kickstart.Seed -Parameters @{ D = $d; I = $iso } {
                { Assert-KsSeedIso -IsoPath $I -Seed (Test-KsSeedFolder $D) } | Should -Throw '*meta-data differs*'
            }
        }
        It 'fails when the image has no Joliet tree' {
            $d = New-TestSeed 'ref-nojoliet'
            $iso = Join-Path $script:IsoTmp 'ref-nojoliet.iso'
            New-RefIso $d $iso -NoJoliet
            InModuleScope Kickstart.Seed -Parameters @{ D = $d; I = $iso } {
                { Assert-KsSeedIso -IsoPath $I -Seed (Test-KsSeedFolder $D) } | Should -Throw '*no Joliet*'
            }
        }
        It 'fails when the label is not cidata' {
            $d = New-TestSeed 'ref-label'
            $iso = Join-Path $script:IsoTmp 'ref-label.iso'
            New-RefIso $d $iso -Label 'config2'
            InModuleScope Kickstart.Seed -Parameters @{ D = $d; I = $iso } {
                { Assert-KsSeedIso -IsoPath $I -Seed (Test-KsSeedFolder $D) } | Should -Throw '*not CIDATA*'
            }
        }
        It 'fails when the image has a file the seed folder does not' {
            $d = New-TestSeed 'ref-extra' @{ 'network-config' = "version: 2`n" }
            $iso = Join-Path $script:IsoTmp 'ref-extra.iso'
            New-RefIso $d $iso
            Remove-Item -LiteralPath (Join-Path $d 'network-config')
            InModuleScope Kickstart.Seed -Parameters @{ D = $d; I = $iso } {
                { Assert-KsSeedIso -IsoPath $I -Seed (Test-KsSeedFolder $D) } | Should -Throw '*unexpected entries*network-config*'
            }
        }
    }

    Context 'building with IMAPI2' -Skip:(-not $OnWindowsHost) {
        It 'builds a verified, private cidata ISO' {
            $d = New-TestSeed 'imapi-ok' @{ 'network-config' = "version: 2`n" }
            $out = Join-Path $script:IsoTmp 'imapi-ok-seed.iso'
            $r = New-KickstartSeedIso -Path $d -OutputPath $out
            $r.Path | Should -Be $out
            $r.JolietVolumeId | Should -BeExactly 'cidata'
            $r.PrimaryVolumeId | Should -Be 'CIDATA'
            $r.Files | Should -Be @('meta-data', 'network-config', 'user-data', 'veeam-proxy-autoinstall.json')
            $acl = Get-Acl -LiteralPath $out
            $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
            $acl.AreAccessRulesProtected | Should -BeTrue
            @($acl.Access).Count | Should -Be 1
            @($acl.Access)[0].IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]) | Should -Be $me
        }
        It 'builds with the UDF bridge too' {
            $d = New-TestSeed 'imapi-udf'
            $r = New-KickstartSeedIso -Path $d -OutputPath (Join-Path $script:IsoTmp 'imapi-udf-seed.iso') -FileSystem Iso9660JolietUdf
            $r.JolietVolumeId | Should -BeExactly 'cidata'
        }
        It 'never overwrites without -Force' {
            $d = New-TestSeed 'imapi-force'
            $out = Join-Path $script:IsoTmp 'imapi-force-seed.iso'
            $null = New-KickstartSeedIso -Path $d -OutputPath $out
            { New-KickstartSeedIso -Path $d -OutputPath $out } | Should -Throw '*already exists*'
            (New-KickstartSeedIso -Path $d -OutputPath $out -Force).Path | Should -Be $out
        }
        It 'refuses <Case>' -TestCases @(
            @{ Case = 'an output not ending in .iso'; Out = 'seed.img'; Msg = '*must end in .iso*' }
            @{ Case = 'an output inside the seed folder'; Out = '<seed>'; Msg = '*inside the seed folder*' }
            @{ Case = 'an output folder that does not exist'; Out = 'missing\x-seed.iso'; Msg = '*does not exist*' }
        ) {
            $d = New-TestSeed ('imapi-ref-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
            $o = if ($Out -eq '<seed>') { Join-Path $d 'x-seed.iso' } else { Join-Path $script:IsoTmp $Out }
            { New-KickstartSeedIso -Path $d -OutputPath $o } | Should -Throw $Msg
            Test-Path -LiteralPath $o | Should -BeFalse
        }
        It 'refuses an output in the kit folder' {
            $d = New-TestSeed 'imapi-kit'
            $kit = InModuleScope Kickstart.Seed { $script:KsKitRoot }
            { New-KickstartSeedIso -Path $d -OutputPath (Join-Path $kit 'x-seed.iso') } | Should -Throw '*kit folder*'
        }
    }

    Context 'building off Windows' -Skip:$OnWindowsHost {
        It 'checks the seed folder, then says IMAPI2 needs Windows' {
            $d = New-TestSeed 'offwin'
            { New-KickstartSeedIso -Path $d -OutputPath (Join-Path $script:IsoTmp 'offwin-seed.iso') } | Should -Throw '*needs Windows*'
            $bad = New-TestSeed 'offwin-bad' @{ 'secrets.json' = '{}' }
            { New-KickstartSeedIso -Path $bad -OutputPath (Join-Path $script:IsoTmp 'offwin-bad-seed.iso') } | Should -Throw '*do not belong*'
        }
    }
}
