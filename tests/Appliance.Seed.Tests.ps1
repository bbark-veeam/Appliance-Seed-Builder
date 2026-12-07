BeforeAll {
    $script:ModulePath = Join-Path (Join-Path $PSScriptRoot '..') 'Appliance.Seed/Appliance.Seed.psd1'
    Import-Module $script:ModulePath -Force
    $script:Examples = Join-Path (Join-Path $PSScriptRoot '..') 'examples'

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
        InModuleScope Appliance.Seed -Parameters @{ Pw = $Pw; Salt = $Salt; Rounds = $Rounds; Want = $Want } {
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
        InModuleScope Appliance.Seed -Parameters @{ Pw = $Pw; Salt = $salt; Want = $want } {
            ConvertTo-KsSha512Crypt -Password $Pw -Salt $Salt | Should -BeExactly $Want
        }
    }

    It 'agrees with openssl passwd -6 when available' {
        $ossl = Get-Command openssl -ErrorAction SilentlyContinue
        $probe = if ($ossl) { 'x' | & $ossl.Source passwd -6 -salt abc -stdin 2>$null } else { $null }
        if (-not ($probe -like '$6$*')) { Set-ItResult -Skipped -Because 'this openssl has no passwd -6'; return }
        $pw = 'Lab-Test-Passw0rd!x'; $salt = 'Q9zr./AbCdEfGh12'
        $in = [System.IO.Path]::GetTempFileName()
        try {
            [System.IO.File]::WriteAllText($in, "$pw`n", (New-Object System.Text.UTF8Encoding($false)))
            $want = (& $ossl.Source passwd -6 -salt $salt -in $in).Trim()
        } finally { Remove-Item -LiteralPath $in -Force }
        InModuleScope Appliance.Seed -Parameters @{ Pw = $pw; Salt = $salt; Want = $want } {
            ConvertTo-KsSha512Crypt -Password $Pw -Salt $Salt | Should -BeExactly $Want
        }
    }

    It 'uses a fresh 16-character salt every time' {
        $ss = ConvertTo-SecureString 'Lab-Test-Passw0rd!x' -AsPlainText -Force
        $a = ConvertTo-AppliancePasswordHash -Password $ss
        $b = ConvertTo-AppliancePasswordHash -Password $ss
        $a | Should -Match '^\$6\$[./0-9A-Za-z]{16}\$[./0-9A-Za-z]{86}$'
        $a | Should -Not -Be $b
    }

    It 'refuses a password that fails the policy' {
        { ConvertTo-AppliancePasswordHash -Password (ConvertTo-SecureString 'short' -AsPlainText -Force) } |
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
        InModuleScope Appliance.Seed -Parameters @{ Pw = $Pw; Expect = $Expect } {
            $errs = Test-KsPasswordPolicy $Pw
            if ($Expect -eq 'pass') { $errs.Count | Should -Be 0 } else { ($errs -join ';') | Should -BeLike "*$Expect*" }
        }
    }
}

Describe 'generated secrets' {
    It 'generates 16-character Base32 MFA keys and GUID recovery tokens' {
        InModuleScope Appliance.Seed {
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
        InModuleScope Appliance.Seed -Parameters @{ In = $In; Out = $Out } { ConvertTo-KsMac $In | Should -Be $Out }
    }
    It 'assigns MACs inside VMware''s manual range from the IP' {
        InModuleScope Appliance.Seed {
            Get-KsAssignedMac (ConvertTo-KsIPv4 '10.0.0.74') | Should -Be '00:50:56:00:00:4a'
            $m = Get-KsAssignedMac (ConvertTo-KsIPv4 '255.255.255.254')
            Test-KsManualVmwareMac $m | Should -BeTrue
        }
    }
}

Describe 'profile' {
    It 'loads the hardened-repository example' {
        $p = Import-ApplianceProfile (Join-Path (Join-Path $script:Examples 'profiles') 'hardened-repo.profile.json')
        $p.Role | Should -Be 'veeam-lhr'
        $p.MacSource | Should -Be 'assign'
    }
    It 'loads a <Product> profile with no role or disk settings' -TestCases @(@{ Product = 'vbr' }, @{ Product = 'em' }) {
        $raw = "{`"schemaVersion`":1,`"name`":`"vsa`",`"product`":`"$Product`",`"network`":{`"prefixLength`":24,`"gateway`":`"10.0.0.1`",`"dns`":[`"10.0.0.3`"]},`"veeamadmin`":{},`"veeamso`":{`"isEnabled`":false}}" | ConvertFrom-Json
        $p = InModuleScope Appliance.Seed -Parameters @{ R = $raw } { ConvertTo-KsProfile $R }
        $p.Product | Should -Be $Product
        $p.Role | Should -Be ''
        $p.SingleDisk | Should -BeFalse
        $p.Iscsi | Should -BeFalse
    }
    It 'refuses <Case>' -TestCases @(
        @{ Case = 'an unknown top-level key'; Override = @{ password = 'x' }; Msg = "*unknown key 'password'*" }
        @{ Case = 'an unknown role'; Override = @{ role = 'repo' }; Msg = '*profile.role*' }
        @{ Case = 'iscsi on a hardened repo'; Override = @{ iscsi = $true }; Msg = '*iscsi*' }
        @{ Case = 'an unknown product'; Override = @{ product = 'vsa' }; Msg = "*must be 'via', 'vbr' or 'em'*" }
        @{ Case = 'a role on a VSA profile'; Override = @{ product = 'vbr' }; Msg = "*profile.role: only valid with product 'via'*" }
        @{ Case = 'singleDisk on an EM profile'; Override = @{ product = 'em' }; Msg = "*profile.singleDisk: only valid with product 'via'*" }
        @{ Case = 'a string boolean'; Override = @{ singleDisk = 'false' }; Msg = '*true or false*' }
        @{ Case = 'hardened repo, veeamso off, no admin MFA'; Override = @{ veeamso = @{ isEnabled = $false } }; Msg = '*isMfaEnabled*' }
        @{ Case = 'an unknown account key'; Override = @{ veeamadmin = @{ isPasswordCrypted = $false } }; Msg = "*unknown key 'isPasswordCrypted'*" }
    ) {
        $raw = New-TestProfile $Override
        InModuleScope Appliance.Seed -Parameters @{ Raw = $raw; Msg = $Msg } { { ConvertTo-KsProfile -Raw $Raw } | Should -Throw $Msg }
    }
}

Describe 'fleet validation' {
    BeforeAll {
        $script:Prof = InModuleScope Appliance.Seed -Parameters @{ Raw = (New-TestProfile) } { ConvertTo-KsProfile -Raw $Raw }
    }
    It 'accepts a valid manifest and fills defaults from the profile' {
        $m = New-TestManifest "hostname,ip,mac`nlhr-01,10.0.0.71,00:50:56:00:00:71`nlhr-02,10.0.0.72/24,00-50-56-00-00-72"
        $r = Test-ApplianceFleet $script:Prof $m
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
        $r = Test-ApplianceFleet $script:Prof (New-TestManifest $Csv)
        $r.Valid | Should -BeFalse
        ($r.Errors -join "`n") | Should -BeLike $Msg
    }
    It 'warns on a non-VMware MAC' {
        $r = Test-ApplianceFleet $script:Prof (New-TestManifest "hostname,ip,mac`na,10.0.0.71,52:54:00:12:34:56")
        $r.Valid | Should -BeTrue
        ($r.Warnings -join "`n") | Should -BeLike "*outside VMware*"
    }
    Context 'assign mode' {
        BeforeAll {
            $script:Assign = InModuleScope Appliance.Seed -Parameters @{ Raw = (New-TestProfile @{ mac = @{ source = 'assign' } }) } { ConvertTo-KsProfile -Raw $Raw }
            $script:Tmp2 = Join-Path ([System.IO.Path]::GetTempPath()) ("ks-mac-" + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $script:Tmp2 | Out-Null
        }
        AfterAll { Remove-Item -LiteralPath $script:Tmp2 -Recurse -Force }

        It 'derives the MAC from the IP' {
            $h = (Test-ApplianceFleet $script:Assign (New-TestManifest "hostname,ip`na,10.0.0.74")).Hosts[0]
            $h.Mac | Should -Be '00:50:56:00:00:4a'
            $h.MacSource | Should -Be 'derived'
        }
        It 'takes a mac column value as an override for that row only' {
            $r = Test-ApplianceFleet $script:Assign (New-TestManifest "hostname,ip,mac`na,10.0.0.74,00:50:56:00:01:74`nb,10.0.0.75,")
            $r.Valid | Should -BeTrue
            $r.Hosts[0].Mac | Should -Be '00:50:56:00:01:74'; $r.Hosts[0].MacSource | Should -Be 'override'
            $r.Hosts[1].MacSource | Should -Be 'derived'
        }
        It 'warns when an override is outside the ESXi manual range' {
            $r = Test-ApplianceFleet $script:Assign (New-TestManifest "hostname,ip,mac`na,10.0.0.74,00:50:56:80:00:01")
            ($r.Warnings -join "`n") | Should -BeLike '*will not accept it as a Manual MAC*'
        }
        It 'flags a derived MAC that is already in use (PowerCLI CSV export)' {
            $csv = Join-Path $script:Tmp2 'existing.csv'
            @('"Parent","Name","MacAddress"', '"old-vm","Network adapter 1","00:50:56:00:00:4A"') | Set-Content -LiteralPath $csv
            $existing = Import-ApplianceExistingMacs $csv
            $r = Test-ApplianceFleet $script:Assign (New-TestManifest "hostname,ip`na,10.0.0.74`nb,10.0.0.75") -ExistingMacs $existing
            $r.Valid | Should -BeFalse
            ($r.Errors -join "`n") | Should -BeLike '*00:50:56:00:00:4a is already in use (in use by old-vm / Network adapter 1)*'
            $r.MacsCheckedAgainstExisting | Should -BeTrue
        }
        It 'clears the conflict with an override' {
            $txt = Join-Path $script:Tmp2 'existing.txt'
            @('# exported', '00:50:56:00:00:4a') | Set-Content -LiteralPath $txt
            $r = Test-ApplianceFleet $script:Assign (New-TestManifest "hostname,ip,mac`na,10.0.0.74,00:50:56:00:01:4a") -ExistingMacs (Import-ApplianceExistingMacs $txt)
            $r.Valid | Should -BeTrue
        }
        It 'reports when no existing-MAC list was given' {
            (Test-ApplianceFleet $script:Assign (New-TestManifest "hostname,ip`na,10.0.0.74")).MacsCheckedAgainstExisting | Should -BeFalse
        }
        It 'refuses an unreadable existing-MAC file' {
            $bad = Join-Path $script:Tmp2 'bad.txt'
            @('00:50:56:00:00:4a', 'not-a-mac') | Set-Content -LiteralPath $bad
            { Import-ApplianceExistingMacs $bad } | Should -Throw '*unreadable*'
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
                $got = InModuleScope Appliance.Seed { Resolve-KsPath 'out' }
                $got | Should -Be ([System.IO.Path]::GetFullPath((Join-Path $here 'out')))
            } finally { Pop-Location }
        } finally { [Environment]::CurrentDirectory = $saved }
    }
    It 'refuses <Case>' -TestCases @(
        @{ Case = 'a network path'; P = '\\server\share\seeds'; Msg = '*network or WSL*' }
        @{ Case = 'a WSL path'; P = '\\wsl.localhost\Ubuntu\home'; Msg = '*network or WSL*' }
        @{ Case = 'a non-file-system provider'; P = 'Env:\seeds'; Msg = '*not a file-system path*' }
    ) {
        InModuleScope Appliance.Seed -Parameters @{ P = $P; Msg = $Msg } { { Resolve-KsPath $P } | Should -Throw $Msg }
    }
    It 'refuses a drive root, a system folder and the kit folder' {
        InModuleScope Appliance.Seed {
            { Assert-KsSafeOutputRoot ([System.IO.Path]::GetPathRoot((Get-Location).ProviderPath)) } | Should -Throw '*drive root*'
            $sys = @(Get-KsProtectedRoots)[0]
            { Assert-KsSafeOutputRoot (Join-Path $sys 'seeds') } | Should -Throw '*system folder*'
            { Assert-KsSafeOutputRoot (Join-Path $script:KsKitRoot 'seeds') } | Should -Throw '*kit folder*'
        }
    }
    It 'creates a new, private run folder and never reuses one' {
        $t = [datetime]'2026-12-02T20:00:00Z'
        $f = InModuleScope Appliance.Seed -Parameters @{ Root = $script:Tmp; T = $t } { New-KsRunFolder -OutputPath $Root -Name 'lab' -Timestamp $T }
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
        { InModuleScope Appliance.Seed -Parameters @{ Root = $script:Tmp; T = $t } { New-KsRunFolder -OutputPath $Root -Name 'lab' -Timestamp $T } } |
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
        $s = InModuleScope Appliance.Seed -Parameters @{ D = $d } { Test-KsSeedFolder $D }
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
        InModuleScope Appliance.Seed -Parameters @{ D = $d; Msg = $Msg } { { Test-KsSeedFolder $D } | Should -Throw $Msg }
    }
    It 'refuses a seed folder with a sub-folder' {
        $d = New-TestSeed 'subdir'
        New-Item -ItemType Directory -Path (Join-Path $d 'extra') | Out-Null
        InModuleScope Appliance.Seed -Parameters @{ D = $d } { { Test-KsSeedFolder $D } | Should -Throw '*sub-folders*extra*' }
    }
    It 'warns on CRLF line endings' {
        $d = New-TestSeed 'crlf' @{ 'meta-data' = "instance-id: x`r`nlocal-hostname: x`r`n" }
        $s = InModuleScope Appliance.Seed -Parameters @{ D = $d } { Test-KsSeedFolder $D }
        $s.Warnings | Should -BeLike '*meta-data*CRLF*'
    }

    Context 'reading back an ISO (reference image)' -Skip:(-not $RefIsoTool) {
        It 'verifies the label, names and content of a matching image' {
            $d = New-TestSeed 'ref-ok'
            $iso = Join-Path $script:IsoTmp 'ref-ok.iso'
            New-RefIso $d $iso
            $img = InModuleScope Appliance.Seed -Parameters @{ D = $d; I = $iso } { Assert-KsSeedIso -IsoPath $I -Seed (Test-KsSeedFolder $D) }
            $img.JolietVolumeId | Should -BeExactly 'cidata'
            @($img.Files | ForEach-Object Name) | Should -Be @('meta-data', 'user-data', 'veeam-proxy-autoinstall.json')
        }
        It 'fails when a file changed after the build' {
            $d = New-TestSeed 'ref-changed'
            $iso = Join-Path $script:IsoTmp 'ref-changed.iso'
            New-RefIso $d $iso
            [System.IO.File]::WriteAllText((Join-Path $d 'meta-data'), "instance-id: other`nlocal-hostname: x`n")
            InModuleScope Appliance.Seed -Parameters @{ D = $d; I = $iso } {
                { Assert-KsSeedIso -IsoPath $I -Seed (Test-KsSeedFolder $D) } | Should -Throw '*meta-data differs*'
            }
        }
        It 'fails when the image has no Joliet tree' {
            $d = New-TestSeed 'ref-nojoliet'
            $iso = Join-Path $script:IsoTmp 'ref-nojoliet.iso'
            New-RefIso $d $iso -NoJoliet
            InModuleScope Appliance.Seed -Parameters @{ D = $d; I = $iso } {
                { Assert-KsSeedIso -IsoPath $I -Seed (Test-KsSeedFolder $D) } | Should -Throw '*no Joliet*'
            }
        }
        It 'fails when the label is not cidata' {
            $d = New-TestSeed 'ref-label'
            $iso = Join-Path $script:IsoTmp 'ref-label.iso'
            New-RefIso $d $iso -Label 'config2'
            InModuleScope Appliance.Seed -Parameters @{ D = $d; I = $iso } {
                { Assert-KsSeedIso -IsoPath $I -Seed (Test-KsSeedFolder $D) } | Should -Throw '*not CIDATA*'
            }
        }
        It 'fails when the image has a file the seed folder does not' {
            $d = New-TestSeed 'ref-extra' @{ 'network-config' = "version: 2`n" }
            $iso = Join-Path $script:IsoTmp 'ref-extra.iso'
            New-RefIso $d $iso
            Remove-Item -LiteralPath (Join-Path $d 'network-config')
            InModuleScope Appliance.Seed -Parameters @{ D = $d; I = $iso } {
                { Assert-KsSeedIso -IsoPath $I -Seed (Test-KsSeedFolder $D) } | Should -Throw '*unexpected entries*network-config*'
            }
        }
    }

    Context 'building with IMAPI2' -Skip:(-not $OnWindowsHost) {
        It 'builds a verified, private cidata ISO' {
            $d = New-TestSeed 'imapi-ok' @{ 'network-config' = "version: 2`n" }
            $out = Join-Path $script:IsoTmp 'imapi-ok-seed.iso'
            $r = New-ApplianceSeedIso -Path $d -OutputPath $out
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
            $r = New-ApplianceSeedIso -Path $d -OutputPath (Join-Path $script:IsoTmp 'imapi-udf-seed.iso') -FileSystem Iso9660JolietUdf
            $r.JolietVolumeId | Should -BeExactly 'cidata'
        }
        It 'never overwrites without -Force' {
            $d = New-TestSeed 'imapi-force'
            $out = Join-Path $script:IsoTmp 'imapi-force-seed.iso'
            $null = New-ApplianceSeedIso -Path $d -OutputPath $out
            { New-ApplianceSeedIso -Path $d -OutputPath $out } | Should -Throw '*already exists*'
            (New-ApplianceSeedIso -Path $d -OutputPath $out -Force).Path | Should -Be $out
        }
        It 'refuses <Case>' -TestCases @(
            @{ Case = 'an output not ending in .iso'; Out = 'seed.img'; Msg = '*must end in .iso*' }
            @{ Case = 'an output inside the seed folder'; Out = '<seed>'; Msg = '*inside the seed folder*' }
            @{ Case = 'an output folder that does not exist'; Out = 'missing\x-seed.iso'; Msg = '*does not exist*' }
        ) {
            $d = New-TestSeed ('imapi-ref-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
            $o = if ($Out -eq '<seed>') { Join-Path $d 'x-seed.iso' } else { Join-Path $script:IsoTmp $Out }
            { New-ApplianceSeedIso -Path $d -OutputPath $o } | Should -Throw $Msg
            Test-Path -LiteralPath $o | Should -BeFalse
        }
        It 'refuses an output in the kit folder' {
            $d = New-TestSeed 'imapi-kit'
            $kit = InModuleScope Appliance.Seed { $script:KsKitRoot }
            { New-ApplianceSeedIso -Path $d -OutputPath (Join-Path $kit 'x-seed.iso') } | Should -Throw '*kit folder*'
        }
    }

    Context 'building off Windows' -Skip:$OnWindowsHost {
        It 'checks the seed folder, then says IMAPI2 needs Windows' {
            $d = New-TestSeed 'offwin'
            { New-ApplianceSeedIso -Path $d -OutputPath (Join-Path $script:IsoTmp 'offwin-seed.iso') } | Should -Throw '*needs Windows*'
            $bad = New-TestSeed 'offwin-bad' @{ 'secrets.json' = '{}' }
            { New-ApplianceSeedIso -Path $bad -OutputPath (Join-Path $script:IsoTmp 'offwin-bad-seed.iso') } | Should -Throw '*do not belong*'
        }
    }
}

Describe 'seed generation' {
    BeforeAll {
        $script:GenTmp = Join-Path ([System.IO.Path]::GetTempPath()) ("ks-gen-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:GenTmp | Out-Null
        $script:AdminPw = 'Lab-Test-Passw0rd!x'
        $script:SoPw = 'Other-Passw0rd!yZq'
        $script:AdminSs = ConvertTo-SecureString $script:AdminPw -AsPlainText -Force
        $script:SoSs = ConvertTo-SecureString $script:SoPw -AsPlainText -Force
        $script:Host1 = [pscustomobject]@{ Hostname = 'repo-01'; Address = '10.0.0.74'; PrefixLength = 24; Gateway = '10.0.0.1'; Dns = @('10.0.0.3', '10.0.0.4'); Mac = '00:50:56:00:00:4a' }
        $script:Sec = [pscustomobject]@{ VeeamAdminMfa = 'JBSWY3DPEHPK3PXQ'; VeeamSoMfa = 'KRSXG5DJNZTQ2345'; RecoveryToken = '11111111-2222-3333-4444-555555555555' }
        function Get-TestHash { param([string]$Pw) InModuleScope Appliance.Seed -Parameters @{ Pw = $Pw } { ConvertTo-KsSha512Crypt -Password $Pw -Salt (New-KsCryptSalt) } }
        function New-ProfileObj { param([hashtable]$Override = @{}) InModuleScope Appliance.Seed -Parameters @{ R = (New-TestProfile $Override) } { ConvertTo-KsProfile $R } }
        function New-VsaProfileObj {
            param([string]$Product)
            $r = New-TestProfile @{ product = $Product }
            $r.PSObject.Properties.Remove('role'); $r.PSObject.Properties.Remove('singleDisk')
            InModuleScope Appliance.Seed -Parameters @{ R = $r } { ConvertTo-KsProfile $R }
        }
        function Write-TestInputs {
            param([string]$Name, [hashtable]$Override = @{}, [string]$Csv = "hostname,ip,mac`nrepo-01,10.0.0.74,00:50:56:00:00:4a`nrepo-02,10.0.0.75,00:50:56:00:00:4b`n")
            $d = Join-Path $script:GenTmp $Name
            New-Item -ItemType Directory -Path $d | Out-Null
            $p = New-TestProfile (@{ name = $Name } + $Override)
            [System.IO.File]::WriteAllText((Join-Path $d 'profile.json'), ($p | ConvertTo-Json -Depth 5))
            [System.IO.File]::WriteAllText((Join-Path $d 'manifest.csv'), $Csv)
            $out = Join-Path $d 'out'
            return [pscustomobject]@{ Dir = $d; Profile = (Join-Path $d 'profile.json'); Manifest = (Join-Path $d 'manifest.csv'); Out = $out }
        }
        $script:OnWin = ($PSVersionTable.PSEdition -eq 'Desktop') -or $IsWindows
    }
    AfterAll { if ($script:GenTmp -and (Test-Path $script:GenTmp)) { Remove-Item -LiteralPath $script:GenTmp -Recurse -Force } }

    Context 'JSON writer' {
        It 'writes Python json.dumps(indent=2) form' {
            $got = InModuleScope Appliance.Seed { ConvertTo-KsJson ([ordered]@{ a = 'x'; b = @('1', '2'); c = [ordered]@{}; d = @(); e = $true; f = 5; g = $null }) }
            $got | Should -BeExactly "{`n  `"a`": `"x`",`n  `"b`": [`n    `"1`",`n    `"2`"`n  ],`n  `"c`": {},`n  `"d`": [],`n  `"e`": true,`n  `"f`": 5,`n  `"g`": null`n}"
        }
        It 'escapes quotes, backslashes, control and non-ASCII characters' {
            $got = InModuleScope Appliance.Seed { ConvertTo-KsJsonString ("q`"b\n`n" + [char]1 + [char]0xE9) }
            $got | Should -BeExactly ('"q\"b\\n\n\u0001' + '\' + 'u00e9"')
            ($got | ConvertFrom-Json) | Should -BeExactly ("q`"b\n`n" + [char]1 + [char]0xE9)
        }
        It 'refuses an unsupported type' {
            InModuleScope Appliance.Seed { { ConvertTo-KsJson ([datetime]::UtcNow) } | Should -Throw '*unsupported type*' }
        }
    }

    Context 'answer file' {
        It 'carries the MFA key for a permanent password and isTempPassword for a temporary one' {
            $p = New-ProfileObj @{ veeamadmin = @{ isMfaEnabled = $true; isTempPassword = $false }; veeamso = @{ isEnabled = $true; isTempPassword = $true } }
            $a = InModuleScope Appliance.Seed -Parameters @{ P = $p; A = (Get-TestHash 'x'); S = (Get-TestHash 'y'); Sec = $script:Sec } {
                New-KsAnswerFile -KsProfile $P -AdminHash $A -SoHash $S -Secrets $Sec
            }
            @($a['veeamadmin'].Keys) | Should -Be @('password', 'isPasswordCrypted', 'mfaSecretKey', 'isMfaEnabled')
            $a['veeamadmin']['mfaSecretKey'] | Should -Be 'JBSWY3DPEHPK3PXQ'
            @($a['veeamso'].Keys) | Should -Be @('password', 'isPasswordCrypted', 'isTempPassword', 'recoveryToken')
        }
        It 'writes a disabled veeamso as isEnabled false only' {
            $p = New-ProfileObj @{ role = 'vbproxy'; veeamso = @{ isEnabled = $false } }
            $a = InModuleScope Appliance.Seed -Parameters @{ P = $p; A = (Get-TestHash 'x'); Sec = $script:Sec } { New-KsAnswerFile -KsProfile $P -AdminHash $A -Secrets $Sec }
            @($a['veeamso'].Keys) | Should -Be @('isEnabled')
            $a['veeamso']['isEnabled'] | Should -BeFalse
        }
        It 'writes applianceRole only for a VIA' {
            $via = InModuleScope Appliance.Seed -Parameters @{ P = (New-ProfileObj); A = (Get-TestHash 'x'); S = (Get-TestHash 'y'); Sec = $script:Sec } { New-KsAnswerFile -KsProfile $P -AdminHash $A -SoHash $S -Secrets $Sec }
            @($via.Keys)[0] | Should -Be 'applianceRole'
            $via['applianceRole']['role'] | Should -Be 'veeam-lhr'
            foreach ($prod in 'vbr', 'em') {
                $p = New-VsaProfileObj $prod
                $a = InModuleScope Appliance.Seed -Parameters @{ P = $p; A = (Get-TestHash 'x'); S = (Get-TestHash 'y'); Sec = $script:Sec } { New-KsAnswerFile -KsProfile $P -AdminHash $A -SoHash $S -Secrets $Sec }
                @($a.Keys) | Should -Be @('ntp', 'veeamadmin', 'veeamso') -Because $prod
            }
        }
        It 'names the autoinstall file for the product and sets is_singledisk only on a VIA' -TestCases @(
            @{ Product = 'via'; File = 'veeam-proxy-autoinstall.json'; Body = "{`n  `"install_mode`": `"install`",`n  `"is_singledisk`": false`n}`n" }
            @{ Product = 'vbr'; File = 'veeam-vbr-autoinstall.json'; Body = "{`n  `"install_mode`": `"install`"`n}`n" }
            @{ Product = 'em'; File = 'veeam-em-autoinstall.json'; Body = "{`n  `"install_mode`": `"install`"`n}`n" }
        ) {
            $p = if ($Product -eq 'via') { New-ProfileObj } else { New-VsaProfileObj $Product }
            $files = InModuleScope Appliance.Seed -Parameters @{ P = $p; H = $script:Host1; Sec = $script:Sec; A = (Get-TestHash 'a'); S = (Get-TestHash 'b') } {
                New-KsSeedFiles -KsProfile $P -HostEntry $H -AdminHash $A -SoHash $S -Secrets $Sec -Stamp 'STAMP'
            }
            @($files.Keys | Sort-Object) | Should -Be @(@('meta-data', 'network-config', 'user-data', $File) | Sort-Object)
            $files[$File] | Should -BeExactly $Body
        }
        It 'adds ntp strict false only when runSync is off' {
            $off = InModuleScope Appliance.Seed -Parameters @{ P = (New-ProfileObj); A = (Get-TestHash 'x'); S = (Get-TestHash 'y'); Sec = $script:Sec } { New-KsAnswerFile -KsProfile $P -AdminHash $A -SoHash $S -Secrets $Sec }
            $off['ntp']['strict'] | Should -BeFalse
            $on = InModuleScope Appliance.Seed -Parameters @{ P = (New-ProfileObj @{ ntp = @{ servers = @('ntp.example.com'); runSync = $true } }); A = (Get-TestHash 'x'); S = (Get-TestHash 'y'); Sec = $script:Sec } { New-KsAnswerFile -KsProfile $P -AdminHash $A -SoHash $S -Secrets $Sec }
            $on['ntp'].Contains('strict') | Should -BeFalse
        }
        It 'refuses a password that is not a hash' {
            InModuleScope Appliance.Seed -Parameters @{ P = (New-ProfileObj); Sec = $script:Sec } {
                { New-KsAnswerFile -KsProfile $P -AdminHash 'Lab-Test-Passw0rd!x' -SoHash 'x' -Secrets $Sec } | Should -Throw '*not a sha512-crypt hash*'
            }
        }
        It 'refuses user-data with <Case>' -TestCases @(
            @{ Case = 'isPasswordCrypted false'; Body = '{"veeamadmin": {"password": "Lab-Test-Passw0rd!x", "isPasswordCrypted": false}}'; Msg = '*not marked isPasswordCrypted*' }
            @{ Case = 'a plaintext password marked crypted'; Body = '{"veeamadmin": {"password": "Lab-Test-Passw0rd!x", "isPasswordCrypted": true}}'; Msg = '*not a sha512-crypt hash*' }
            @{ Case = 'a disabled account with a password'; Body = '{"veeamadmin": {"password": "$6$abcdefgh$' + ('a' * 86) + '", "isPasswordCrypted": true}, "veeamso": {"isEnabled": false, "password": "x"}}'; Msg = '*disabled but carries a password*' }
        ) {
            $ud = "#cloud-config`nwrite_files:`n  - path: /x`n    permissions: '0600'`n    content: |`n      $Body`n"
            InModuleScope Appliance.Seed -Parameters @{ Ud = $ud; Msg = $Msg } { { Assert-KsUserDataSafe $Ud } | Should -Throw $Msg }
        }
        It 'writes the expected network-config' {
            $nc = InModuleScope Appliance.Seed -Parameters @{ H = $script:Host1 } { ConvertTo-KsNetworkConfig $H }
            $nc | Should -BeExactly "version: 2`nethernets:`n  nic0:`n    match:`n      macaddress: `"00:50:56:00:00:4a`"`n    addresses: [10.0.0.74/24]`n    routes:`n      - to: 0.0.0.0/0`n        via: 10.0.0.1`n    nameservers:`n      addresses: [10.0.0.3, 10.0.0.4]`n"
        }
        It 'loads a profile that leaves the optional keys out' {
            $raw = '{"schemaVersion":1,"name":"min","product":"via","role":"vbproxy","network":{"prefixLength":24,"gateway":"10.0.0.1","dns":["10.0.0.3"]},"veeamadmin":{},"veeamso":{}}' | ConvertFrom-Json
            $p = InModuleScope Appliance.Seed -Parameters @{ R = $raw } { ConvertTo-KsProfile $R }
            $p.MacSource | Should -Be 'manifest'
            $p.Ntp | Should -BeNullOrEmpty
            $p.Network.DnsSuffix | Should -Be ''
        }
    }

    It 'matches the lab-proven Python helper byte for byte (hashes and stamp aside)' {
        $py = Get-Command python3 -ErrorAction SilentlyContinue
        $helper = Join-Path (Join-Path $PSScriptRoot '..') 'internal/tools/make-test-seed.py'
        if (-not $py -or -not (Test-Path $helper)) { Set-ItResult -Skipped -Because 'python3 or the helper is not available'; return }
        $d = Join-Path $script:GenTmp 'py'; New-Item -ItemType Directory -Path $d | Out-Null
        $params = @{ product = 'via'; hostname = 'repo-01'; role = 'veeam-lhr'; iscsi = $false; single_disk = $false
            veeamadmin = @{ isMfaEnabled = $true; isTempPassword = $false }; veeamso = @{ isEnabled = $true; isTempPassword = $false }
            ntp = @{ servers = @('ntp.example.com'); runSync = $false }
            network = @{ mac = '00:50:56:00:00:4a'; ip_cidr = '10.0.0.74/24'; gateway = '10.0.0.1'; dns = @('10.0.0.3', '10.0.0.4') } }
        [System.IO.File]::WriteAllText((Join-Path $d 'params.json'), ($params | ConvertTo-Json -Depth 4))
        $envs = @{ KS_VEEAMADMIN_PW = $script:AdminPw; KS_VEEAMSO_PW = $script:SoPw; KS_VEEAMADMIN_MFA = $script:Sec.VeeamAdminMfa; KS_VEEAMSO_MFA = $script:Sec.VeeamSoMfa; KS_VEEAMSO_TOKEN = $script:Sec.RecoveryToken }
        foreach ($k in $envs.Keys) { Set-Item "env:$k" $envs[$k] }
        try { & $py.Source -I $helper (Join-Path $d 'params.json') --out (Join-Path $d 'py') --no-iso | Out-Null }
        finally { foreach ($k in $envs.Keys) { Remove-Item "env:$k" } }
        $p = New-ProfileObj @{ veeamadmin = @{ isMfaEnabled = $true; isTempPassword = $false } }
        $files = InModuleScope Appliance.Seed -Parameters @{ P = $p; H = $script:Host1; Sec = $script:Sec; A = (Get-TestHash 'a'); S = (Get-TestHash 'b') } {
            New-KsSeedFiles -KsProfile $P -HostEntry $H -AdminHash $A -SoHash $S -Secrets $Sec -Stamp 'STAMP'
        }
        foreach ($name in $files.Keys) {
            $theirs = [System.IO.File]::ReadAllText((Join-Path (Join-Path (Join-Path $d 'py') 'repo-01') $name))
            $norm = { param($t) ($t -replace '\$6\$[^"]+', 'HASH') -replace 'repo-01-\d{8}T\d{6}Z', 'repo-01-STAMP' }
            (& $norm $files[$name]) | Should -BeExactly (& $norm $theirs) -Because $name
        }
    }

    Context 'secrets' {
        It 'generates only what the profile needs, with distinct MFA keys' {
            $s = InModuleScope Appliance.Seed -Parameters @{ P = (New-ProfileObj) } { Get-KsRunSecrets -KsProfile $P }
            $s.VeeamAdminMfa | Should -Match '^[A-Z2-7]{16}$'
            $s.VeeamSoMfa | Should -Match '^[A-Z2-7]{16}$'
            $s.VeeamAdminMfa | Should -Not -Be $s.VeeamSoMfa
            $t = InModuleScope Appliance.Seed -Parameters @{ P = (New-ProfileObj @{ veeamadmin = @{ isTempPassword = $true }; veeamso = @{ isEnabled = $true; isTempPassword = $true } }) } { Get-KsRunSecrets -KsProfile $P }
            $t.VeeamAdminMfa | Should -BeNullOrEmpty
            $t.VeeamSoMfa | Should -BeNullOrEmpty
            $t.RecoveryToken | Should -Match '^[0-9A-F-]{36}$'
        }
        It 'reads back the secrets file it writes' {
            $f = Join-Path $script:GenTmp 'roundtrip-secrets.json'
            $text = InModuleScope Appliance.Seed -Parameters @{ Sec = $script:Sec } { ConvertTo-KsSecretsJson -Secrets $Sec -ProfileName 'x' -BuiltUtc 'now' }
            [System.IO.File]::WriteAllText($f, $text)
            $s = InModuleScope Appliance.Seed -Parameters @{ P = (New-ProfileObj); F = $f } { Get-KsRunSecrets -KsProfile $P -Path $F }
            $s.VeeamAdminMfa | Should -Be $script:Sec.VeeamAdminMfa
            $s.VeeamSoMfa | Should -Be $script:Sec.VeeamSoMfa
            $s.RecoveryToken | Should -Be $script:Sec.RecoveryToken
            $s.Source | Should -Be $f
        }
        It 'refuses a secrets file with <Case>' -TestCases @(
            @{ Case = 'a missing key'; Json = '{"schemaVersion":1,"veeamso":{"mfaSecretKey":"KRSXG5DJNZTQ2345","recoveryToken":"11111111-2222-3333-4444-555555555555"}}'; Msg = '*veeamadmin.mfaSecretKey: required*' }
            @{ Case = 'a key the profile does not use'; Json = '{"schemaVersion":1,"veeamadmin":{"mfaSecretKey":"JBSWY3DPEHPK3PXQ"},"veeamso":{"mfaSecretKey":"KRSXG5DJNZTQ2345","recoveryToken":"11111111-2222-3333-4444-555555555555"}}'; Temp = $true; Msg = '*veeamadmin.mfaSecretKey: not used*' }
            @{ Case = 'a bad Base32 key'; Json = '{"schemaVersion":1,"veeamadmin":{"mfaSecretKey":"jbswy3dpehpk3pxq"},"veeamso":{"mfaSecretKey":"KRSXG5DJNZTQ2345","recoveryToken":"11111111-2222-3333-4444-555555555555"}}'; Msg = '*16-character Base32*' }
            @{ Case = 'equal MFA keys'; Json = '{"schemaVersion":1,"veeamadmin":{"mfaSecretKey":"JBSWY3DPEHPK3PXQ"},"veeamso":{"mfaSecretKey":"JBSWY3DPEHPK3PXQ","recoveryToken":"11111111-2222-3333-4444-555555555555"}}'; Msg = '*must differ*' }
            @{ Case = 'an unknown key'; Json = '{"schemaVersion":1,"password":"x"}'; Msg = "*unknown key 'password'*" }
        ) {
            $f = Join-Path $script:GenTmp ("bad-secrets-" + [guid]::NewGuid().ToString('N') + '.json')
            [System.IO.File]::WriteAllText($f, $Json)
            $over = if ($Temp) { @{ veeamadmin = @{ isTempPassword = $true } } } else { @{} }
            InModuleScope Appliance.Seed -Parameters @{ P = (New-ProfileObj $over); F = $f; Msg = $Msg } { { Get-KsRunSecrets -KsProfile $P -Path $F } | Should -Throw $Msg }
        }
    }

    Context 'New-ApplianceSeeds' {
        It 'writes a complete run with no plaintext password anywhere' {
            $in = Write-TestInputs 'full'
            $r = New-ApplianceSeeds -ProfilePath $in.Profile -ManifestPath $in.Manifest -OutputPath $in.Out -VeeamAdminPassword $script:AdminSs -VeeamSoPassword $script:SoSs -NoIso
            foreach ($f in 'run-report.txt', 'hosts.csv', 'dns-records.csv', 'New-DnsRecords.ps1', 'secrets.json') { Test-Path (Join-Path $r.RunFolder $f) | Should -BeTrue -Because $f }
            foreach ($h in 'repo-01', 'repo-02') {
                @(Get-ChildItem (Join-Path (Join-Path $r.RunFolder 'seeds') $h) | ForEach-Object Name | Sort-Object) | Should -Be @('meta-data', 'network-config', 'user-data', 'veeam-proxy-autoinstall.json')
            }
            foreach ($f in Get-ChildItem $r.RunFolder -Recurse -File) {
                $t = [System.IO.File]::ReadAllText($f.FullName)
                $t.Contains($script:AdminPw) | Should -BeFalse -Because $f.Name
                $t.Contains($script:SoPw) | Should -BeFalse -Because $f.Name
            }
            $ud1 = [System.IO.File]::ReadAllText((Join-Path $r.RunFolder 'seeds/repo-01/user-data'))
            $ud2 = [System.IO.File]::ReadAllText((Join-Path $r.RunFolder 'seeds/repo-02/user-data'))
            $h1 = [regex]::Matches($ud1, '\$6\$[^"]+') | ForEach-Object Value
            $h2 = [regex]::Matches($ud2, '\$6\$[^"]+') | ForEach-Object Value
            @($h1).Count | Should -Be 2
            @($h1 | Where-Object { $h2 -contains $_ }).Count | Should -Be 0
            $sec = Get-Content (Join-Path $r.RunFolder 'secrets.json') -Raw | ConvertFrom-Json
            $ud1.Contains($sec.veeamadmin.mfaSecretKey) | Should -BeTrue
            $ud2.Contains($sec.veeamadmin.mfaSecretKey) | Should -BeTrue
            $report = [System.IO.File]::ReadAllText($r.Report)
            $report.Contains($sec.veeamadmin.mfaSecretKey) | Should -BeFalse
            $report.Contains($sec.veeamso.recoveryToken) | Should -BeFalse
            $report | Should -Not -Match '\$6\$'
        }
        It 'writes a <Product> run with its own autoinstall file and report' -TestCases @(
            @{ Product = 'vbr'; File = 'veeam-vbr-autoinstall.json'; Says = '*VSA, Backup & Replication server*Veeam Software Appliance ISO*' }
            @{ Product = 'em'; File = 'veeam-em-autoinstall.json'; Says = '*VSA, Enterprise Manager*Veeam Software Appliance ISO*' }
        ) {
            $in = Write-TestInputs "run-$Product" @{ product = $Product }
            $j = Get-Content $in.Profile -Raw | ConvertFrom-Json
            $j.PSObject.Properties.Remove('role'); $j.PSObject.Properties.Remove('singleDisk')
            [System.IO.File]::WriteAllText($in.Profile, ($j | ConvertTo-Json -Depth 5))
            $r = New-ApplianceSeeds -ProfilePath $in.Profile -ManifestPath $in.Manifest -OutputPath $in.Out -VeeamAdminPassword $script:AdminSs -VeeamSoPassword $script:SoSs -NoIso
            @(Get-ChildItem (Join-Path $r.RunFolder 'seeds/repo-01') | ForEach-Object Name | Sort-Object) | Should -Be @(@('meta-data', 'network-config', 'user-data', $File) | Sort-Object)
            [System.IO.File]::ReadAllText((Join-Path $r.RunFolder 'seeds/repo-01/user-data')) | Should -Not -Match 'applianceRole'
            [System.IO.File]::ReadAllText($r.Report) | Should -BeLike $Says
            $null = InModuleScope Appliance.Seed -Parameters @{ D = (Join-Path $r.RunFolder 'seeds/repo-01') } { Test-KsSeedFolder $D }
        }
        It 'reuses the MFA keys and recovery token from an earlier run' {
            $in = Write-TestInputs 'reuse'
            $first = New-ApplianceSeeds -ProfilePath $in.Profile -ManifestPath $in.Manifest -OutputPath $in.Out -VeeamAdminPassword $script:AdminSs -VeeamSoPassword $script:SoSs -NoIso
            Start-Sleep -Seconds 1
            $second = New-ApplianceSeeds -ProfilePath $in.Profile -ManifestPath $in.Manifest -OutputPath $in.Out -VeeamAdminPassword $script:AdminSs -VeeamSoPassword $script:SoSs -NoIso -SecretsPath $first.SecretsFile
            $a = Get-Content $first.SecretsFile -Raw | ConvertFrom-Json
            $b = Get-Content $second.SecretsFile -Raw | ConvertFrom-Json
            $b.veeamadmin.mfaSecretKey | Should -Be $a.veeamadmin.mfaSecretKey
            $b.veeamso.recoveryToken | Should -Be $a.veeamso.recoveryToken
            [System.IO.File]::ReadAllText($second.Report) | Should -BeLike "*reused from $($first.SecretsFile)*"
        }
        It 'writes nothing when <Case>' -TestCases @(
            @{ Case = 'the manifest is invalid'; Csv = "hostname,ip,mac`nrepo-01,10.0.0.74,00:50:56:00:00:4a`nrepo-01,10.0.0.75,00:50:56:00:00:4b`n"; Admin = 'Lab-Test-Passw0rd!x'; So = 'Other-Passw0rd!yZq'; Msg = '*duplicate hostname*' }
            @{ Case = 'a password fails the policy'; Admin = 'short'; So = 'Other-Passw0rd!yZq'; Msg = '*15+ characters*' }
            @{ Case = 'the passwords are equal'; Admin = 'Lab-Test-Passw0rd!x'; So = 'Lab-Test-Passw0rd!x'; Msg = '*must differ*' }
        ) {
            $args1 = @{ Name = ('none-' + [guid]::NewGuid().ToString('N').Substring(0, 8)) }
            if ($Csv) { $args1.Csv = $Csv }
            $in = Write-TestInputs @args1
            { New-ApplianceSeeds -ProfilePath $in.Profile -ManifestPath $in.Manifest -OutputPath $in.Out -NoIso `
                -VeeamAdminPassword (ConvertTo-SecureString $Admin -AsPlainText -Force) -VeeamSoPassword (ConvertTo-SecureString $So -AsPlainText -Force) } | Should -Throw $Msg
            Test-Path $in.Out | Should -BeFalse
        }
        It 'refuses -VeeamSoPassword when veeamso is disabled' {
            $in = Write-TestInputs 'so-off' @{ role = 'vbproxy'; veeamso = @{ isEnabled = $false } }
            { New-ApplianceSeeds -ProfilePath $in.Profile -ManifestPath $in.Manifest -OutputPath $in.Out -VeeamAdminPassword $script:AdminSs -VeeamSoPassword $script:SoSs -NoIso } | Should -Throw '*veeamso is disabled*'
            $r = New-ApplianceSeeds -ProfilePath $in.Profile -ManifestPath $in.Manifest -OutputPath $in.Out -VeeamAdminPassword $script:AdminSs -NoIso
            (Get-Content (Join-Path $r.RunFolder 'secrets.json') -Raw | ConvertFrom-Json).PSObject.Properties.Name | Should -Not -Contain 'veeamso'
        }
        It 'removes the run folder when a step fails part-way' {
            $in = Write-TestInputs 'midfail'
            Mock -ModuleName Appliance.Seed Format-KsRunReport { throw 'report failed' }
            { New-ApplianceSeeds -ProfilePath $in.Profile -ManifestPath $in.Manifest -OutputPath $in.Out -VeeamAdminPassword $script:AdminSs -VeeamSoPassword $script:SoSs -NoIso } | Should -Throw '*report failed*'
            @(Get-ChildItem $in.Out -Force).Count | Should -Be 0
        }
        It 'needs -NoIso off Windows, before writing anything' -Skip:$OnWindowsHost {
            $in = Write-TestInputs 'offwin-run'
            { New-ApplianceSeeds -ProfilePath $in.Profile -ManifestPath $in.Manifest -OutputPath $in.Out -VeeamAdminPassword $script:AdminSs -VeeamSoPassword $script:SoSs } | Should -Throw '*needs Windows*'
            Test-Path $in.Out | Should -BeFalse
        }
        It 'builds a verified seed ISO per host on Windows' -Skip:(-not $OnWindowsHost) {
            $in = Write-TestInputs 'win-iso'
            $r = New-ApplianceSeeds -ProfilePath $in.Profile -ManifestPath $in.Manifest -OutputPath $in.Out -VeeamAdminPassword $script:AdminSs -VeeamSoPassword $script:SoSs
            @($r.Hosts | ForEach-Object IsoName) | Should -Be @('repo-01-seed.iso', 'repo-02-seed.iso')
            foreach ($h in $r.Hosts) {
                $iso = Join-Path (Join-Path $r.RunFolder 'iso') $h.IsoName
                $img = InModuleScope Appliance.Seed -Parameters @{ I = $iso } { Read-KsIsoImage $I }
                $img.JolietVolumeId | Should -BeExactly 'cidata'
                @($img.Files | ForEach-Object Name | Sort-Object) | Should -Be @('meta-data', 'network-config', 'user-data', 'veeam-proxy-autoinstall.json')
            }
            [System.IO.File]::ReadAllText($r.Report) | Should -BeLike '*repo-01-seed.iso*'
        }
    }
}

Describe 'seed builder support' {
    BeforeAll {
        $script:SbTmp = Join-Path ([System.IO.Path]::GetTempPath()) ("ks-sb-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:SbTmp | Out-Null
        function New-TestDoc {
            param([hashtable]$Extra = @{})
            $a = @{ Name = 'sb'; Role = 'vbproxy'; PrefixLength = 24; Gateway = '10.0.0.1'; Dns = @('10.0.0.3'); DnsSuffix = 'lab.example' }
            foreach ($k in $Extra.Keys) { $a[$k] = $Extra[$k] }
            New-ApplianceProfileDocument @a
        }
        $script:Rows = @(
            @{ vm_name = 'vm-a'; hostname = 'proxy-a'; ip = '10.0.0.75'; gateway = ''; dns = ''; mac = '' }
            @{ hostname = 'proxy-b'; ip = '10.0.0.76' }
        )
    }
    AfterAll { if ($script:SbTmp -and (Test-Path $script:SbTmp)) { Remove-Item -LiteralPath $script:SbTmp -Recurse -Force } }

    Context 'profile documents' {
        It 'builds a document that validates to the same settings' {
            $p = ConvertTo-ApplianceProfile (New-TestDoc @{ Iscsi = $true; SingleDisk = $true; NtpServers = @('ntp1.lab.example, 10.0.0.9'); NtpRunSync = $false; VeeamAdminTemp = $true; VeeamSoTemp = $true })
            $p.Role | Should -Be 'vbproxy'; $p.Iscsi | Should -BeTrue; $p.SingleDisk | Should -BeTrue
            $p.Ntp.Servers | Should -Be @('ntp1.lab.example', '10.0.0.9'); $p.Ntp.RunSync | Should -BeFalse
            $p.VeeamAdmin.IsTempPassword | Should -BeTrue; $p.VeeamSo.IsTempPassword | Should -BeTrue
            $p.Source | Should -Be '(entered in the seed builder)'
        }
        It 'builds a <Product> document without role, iscsi or singleDisk' -TestCases @(@{ Product = 'vbr' }, @{ Product = 'em' }) {
            $d = New-TestDoc @{ Product = $Product; Role = 'veeam-lhr'; Iscsi = $true; SingleDisk = $true }
            foreach ($k in 'role', 'iscsi', 'singleDisk') { $d.Contains($k) | Should -BeFalse -Because $k }
            $p = ConvertTo-ApplianceProfile $d
            $p.Product | Should -Be $Product
            $p.SingleDisk | Should -BeFalse
        }
        It 'keeps a single DNS server as a list and splits several' {
            (New-TestDoc).network.dns | Should -BeOfType [string]
            @((New-TestDoc).network.dns).Count | Should -Be 1
            ((New-TestDoc).network.dns -is [array]) | Should -BeTrue
            (New-TestDoc @{ Dns = '10.0.0.3; 10.0.0.4 10.0.0.5' }).network.dns | Should -Be @('10.0.0.3', '10.0.0.4', '10.0.0.5')
        }
        It 'leaves out ntp, gateway and dnsSuffix when blank' {
            $d = New-TestDoc @{ Gateway = ' '; DnsSuffix = ''; NtpServers = @('') }
            $d.Contains('ntp') | Should -BeFalse
            $d.network.Contains('gateway') | Should -BeFalse
            $d.network.Contains('dnsSuffix') | Should -BeFalse
        }
        It 'writes veeamso as disabled with no other keys' {
            $d = New-TestDoc @{ VeeamSoEnabled = $false; VeeamSoTemp = $true }
            @($d.veeamso.Keys) | Should -Be @('isEnabled')
            (ConvertTo-ApplianceProfile $d).VeeamSo.IsEnabled | Should -BeFalse
        }
        It 'reports every problem in an invalid document' {
            $d = New-TestDoc @{ Role = 'veeam-lhr'; Iscsi = $true; VeeamSoEnabled = $false }
            { ConvertTo-ApplianceProfile $d } | Should -Throw '*iscsi: only valid*hardened repository with veeamso disabled*'
        }
        It 'saves a profile that Import-ApplianceProfile reads back identically' {
            $f = Join-Path $script:SbTmp 'saved.json'
            $d = New-TestDoc @{ NtpServers = 'ntp.lab.example' }
            Export-ApplianceProfile -Document $d -Path $f | Should -Be $f
            $a = Import-ApplianceProfile $f
            $b = ConvertTo-ApplianceProfile $d
            ($a | Select-Object * -ExcludeProperty Source | ConvertTo-Json -Depth 5) | Should -Be ($b | Select-Object * -ExcludeProperty Source | ConvertTo-Json -Depth 5)
            [System.IO.File]::ReadAllBytes($f)[0] | Should -Not -Be 0xEF
        }
        It 'does not save an invalid profile or a non-.json path' {
            $f = Join-Path $script:SbTmp 'bad.json'
            { Export-ApplianceProfile -Document (New-TestDoc @{ PrefixLength = 40 }) -Path $f } | Should -Throw '*prefixLength*'
            Test-Path $f | Should -BeFalse
            { Export-ApplianceProfile -Document (New-TestDoc) -Path (Join-Path $script:SbTmp 'p.txt') } | Should -Throw '*must end in .json*'
        }
        It 'checks passwords against the appliance policy' {
            Test-AppliancePassword 'Lab-Test-Passw0rd!x' | Should -BeNullOrEmpty
            Test-AppliancePassword 'short' | Should -Contain '15+ characters'
            Test-AppliancePassword '' | Should -Not -BeNullOrEmpty
        }
    }

    Context 'host lists' {
        It 'turns grid rows into a manifest, keeping blank rows for line numbers' {
            $m = ConvertTo-ApplianceManifest @($script:Rows[0], @{}, @{ hostname = 'bad_name'; ip = '10.0.0.77' })
            $m.Columns | Should -Be @('vm_name', 'hostname', 'ip', 'gateway', 'dns', 'mac')
            $m.Rows.Count | Should -Be 3
            $r = Test-ApplianceSeedRun -ApplianceProfile (New-TestDoc) -Manifest $m
            $r.Valid | Should -BeFalse
            $r.Errors | Should -BeLike "manifest line 4 (bad_name)*"
        }
        It 'saves a CSV that Import-ApplianceManifest reads back, without blank rows' {
            $f = Join-Path $script:SbTmp 'hosts.csv'
            $rows = @($script:Rows[0], @{}, @{ hostname = 'proxy-c'; ip = '10.0.0.78'; dns = '10.0.0.3;10.0.0.4'; vm_name = 'site, rack 1' })
            Export-ApplianceManifest -Rows $rows -Path $f | Out-Null
            $back = Import-ApplianceManifest $f
            $back.Rows.Count | Should -Be 2
            $back.Rows[1].vm_name | Should -Be 'site, rack 1'
            $back.Rows[1].dns | Should -Be '10.0.0.3;10.0.0.4'
            (Get-Content $f -TotalCount 1) | Should -BeExactly 'vm_name,hostname,ip,gateway,dns,mac'
        }
        It 'refuses a non-.csv path' {
            { Export-ApplianceManifest -Rows $script:Rows -Path (Join-Path $script:SbTmp 'h.txt') } | Should -Throw '*must end in .csv*'
        }
    }

    Context 'Test-ApplianceSeedRun' {
        It 'returns the hosts with the MAC each seed will use' {
            $r = Test-ApplianceSeedRun -ApplianceProfile (New-TestDoc) -Manifest (ConvertTo-ApplianceManifest $script:Rows)
            $r.Valid | Should -BeTrue
            @($r.Hosts | ForEach-Object Mac) | Should -Be @('00:50:56:00:00:4b', '00:50:56:00:00:4c')
            $r.Hosts[0].VmName | Should -Be 'vm-a'
            $r.Hosts[1].VmName | Should -Be 'proxy-b'
            $r.SecretsSource | Should -Be 'generated'
        }
        It 'lists profile problems one per error, without throwing' {
            $r = Test-ApplianceSeedRun -ApplianceProfile (New-TestDoc @{ Role = 'veeam-lhr'; Iscsi = $true; VeeamSoEnabled = $false }) -Manifest (ConvertTo-ApplianceManifest $script:Rows)
            $r.Valid | Should -BeFalse
            $r.Errors.Count | Should -Be 2
            $r.Errors[0] | Should -BeLike 'profile.iscsi*'
        }
        It 'reports an unreadable existing-MAC file and a secrets file that does not fit the profile' {
            $mac = Join-Path $script:SbTmp 'macs.txt'; [System.IO.File]::WriteAllText($mac, "not-a-mac`n")
            $sec = Join-Path $script:SbTmp 'sec.json'
            [System.IO.File]::WriteAllText($sec, '{"schemaVersion":1,"veeamadmin":{"mfaSecretKey":"JBSWY3DPEHPK3PXQ"}}')
            $r = Test-ApplianceSeedRun -ApplianceProfile (New-TestDoc) -Manifest (ConvertTo-ApplianceManifest $script:Rows) -ExistingMacsPath $mac -SecretsPath $sec
            $r.Valid | Should -BeFalse
            ($r.Errors -join "`n") | Should -BeLike '*unreadable*'
            ($r.Errors -join "`n") | Should -BeLike '*veeamso.recoveryToken: required*'
            $r.SecretsSource | Should -BeNullOrEmpty
        }
    }

    Context 'New-ApplianceSeeds from the builder' {
        It 'builds from a document and grid rows' {
            $ss1 = ConvertTo-SecureString 'Lab-Test-Passw0rd!x' -AsPlainText -Force
            $ss2 = ConvertTo-SecureString 'Other-Passw0rd!yZq' -AsPlainText -Force
            $r = New-ApplianceSeeds -ApplianceProfile (New-TestDoc) -Manifest (ConvertTo-ApplianceManifest $script:Rows) -OutputPath (Join-Path $script:SbTmp 'out') -VeeamAdminPassword $ss1 -VeeamSoPassword $ss2 -NoIso
            @($r.Hosts | ForEach-Object Hostname) | Should -Be @('proxy-a', 'proxy-b')
            $report = [System.IO.File]::ReadAllText($r.Report)
            $report | Should -BeLike '*Profile:   sb  ((entered in the seed builder))*'
            $report | Should -BeLike '*Manifest:  (entered in the seed builder)*'
        }
        It 'refuses an object that is not a profile' {
            { New-ApplianceSeeds -ApplianceProfile ([pscustomobject]@{ Name = 'x' }) -Manifest (ConvertTo-ApplianceManifest $script:Rows) -NoIso } | Should -Throw "*Not a profile*"
        }
    }
}

Describe 'reference fixtures (from the lab-proven Python helper)' {
    BeforeAll { $script:Fx = Join-Path $PSScriptRoot 'fixtures' }

    It 'reproduces every sha512-crypt vector' {
        $vectors = Get-Content (Join-Path $script:Fx 'crypt-vectors.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        @($vectors).Count | Should -BeGreaterThan 0
        foreach ($v in $vectors) {
            $pw = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($v.password_b64))
            InModuleScope Appliance.Seed -Parameters @{ Pw = $pw; Salt = $v.salt; Want = $v.hash } {
                ConvertTo-KsSha512Crypt -Password $Pw -Salt $Salt | Should -BeExactly $Want
            }
        }
    }

    It 'writes the reference seed byte for byte (hashes and stamp aside)' {
        $raw = New-TestProfile @{ veeamadmin = @{ isMfaEnabled = $true; isTempPassword = $false } }
        $hostEntry = [pscustomobject]@{ Hostname = 'repo-01'; Address = '10.0.0.74'; PrefixLength = 24; Gateway = '10.0.0.1'; Dns = @('10.0.0.3', '10.0.0.4'); Mac = '00:50:56:00:00:4a' }
        $sec = [pscustomobject]@{ VeeamAdminMfa = 'JBSWY3DPEHPK3PXQ'; VeeamSoMfa = 'KRSXG5DJNZTQ2345'; RecoveryToken = '11111111-2222-3333-4444-555555555555' }
        $files = InModuleScope Appliance.Seed -Parameters @{ R = $raw; H = $hostEntry; Sec = $sec } {
            $p = ConvertTo-KsProfile $R
            $a = ConvertTo-KsSha512Crypt -Password 'Lab-Test-Passw0rd!x' -Salt (New-KsCryptSalt)
            $s = ConvertTo-KsSha512Crypt -Password 'Other-Passw0rd!yZq' -Salt (New-KsCryptSalt)
            New-KsSeedFiles -KsProfile $p -HostEntry $H -AdminHash $a -SoHash $s -Secrets $Sec -Stamp '20260101T000000Z'
        }
        $norm = { param($t) ($t -replace '\$6\$[^"]+', 'HASH') -replace 'repo-01-\d{8}T\d{6}Z', 'repo-01-STAMP' }
        @($files.Keys | Sort-Object) | Should -Be @('meta-data', 'network-config', 'user-data', 'veeam-proxy-autoinstall.json')
        foreach ($name in $files.Keys) {
            $want = [System.IO.File]::ReadAllText((Join-Path (Join-Path $script:Fx 'reference-seed') $name))
            (& $norm $files[$name]) | Should -BeExactly $want -Because $name
        }
    }
}

Describe 'Seed Builder GUI' {
    It 'builds the form, validates a sample list and applies the rules (self-test)' -Skip:(-not $OnWindowsHost) {
        $gui = Join-Path (Join-Path $PSScriptRoot '..') 'SeedBuilder.ps1'
        $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File $gui -SelfTest 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 0 -Because $out
        $out | Should -BeLike '*SELFTEST OK*'
    }
}

Describe 'repository examples' {
    BeforeAll {
        $script:Ex = Join-Path (Join-Path $PSScriptRoot '..') 'examples'
        $script:Run = @(Get-ChildItem (Join-Path $script:Ex 'run') -Directory)[0].FullName
    }
    It 'pairs every example profile with a host list that validates' -TestCases @(
        @{ Profile = 'hardened-repo'; Hosts = 'site1-repos'; Existing = $null; Count = 3 }
        @{ Profile = 'proxy'; Hosts = 'site1-proxies'; Existing = 'existing-macs'; Count = 3 }
        @{ Profile = 'storage-proxy'; Hosts = 'site2-storage-proxies'; Existing = $null; Count = 2 }
        @{ Profile = 'backup-server'; Hosts = 'site1-backup-server'; Existing = $null; Count = 1 }
        @{ Profile = 'enterprise-manager'; Hosts = 'hq-enterprise-manager'; Existing = $null; Count = 1 }
    ) {
        $p = Import-ApplianceProfile (Join-Path $script:Ex "profiles/$Profile.profile.json")
        $ex = if ($Existing) { @(Import-ApplianceExistingMacs (Join-Path $script:Ex "host-lists/$Existing.csv")) } else { @() }
        $r = Test-ApplianceFleet -Profile $p -Manifest (Import-ApplianceManifest (Join-Path $script:Ex "host-lists/$Hosts.csv")) -ExistingMacs $ex
        $r.Errors | Should -BeNullOrEmpty
        @($r.Hosts).Count | Should -Be $Count
    }
    It 'has seed ISOs that match their seed folders' {
        foreach ($d in Get-ChildItem (Join-Path $script:Run 'seeds') -Directory) {
            InModuleScope Appliance.Seed -Parameters @{ D = $d.FullName; I = (Join-Path (Join-Path $script:Run 'iso') "$($d.Name)-seed.iso") } {
                $null = Assert-KsSeedIso -IsoPath $I -Seed (Test-KsSeedFolder $D)
            }
        }
    }
    It 'has answer files identical to the JSON inside each user-data' {
        foreach ($f in Get-ChildItem (Join-Path $script:Ex 'answer-files') -File) {
            $h = $f.Name.Split('.')[0]
            $ud = [System.IO.File]::ReadAllText((Join-Path $script:Run "seeds/$h/user-data"))
            $inner = (($ud -split "content: \|`n", 2)[1] -split "`n" | ForEach-Object { if ($_.Length -ge 6) { $_.Substring(6) } else { $_ } }) -join "`n"
            [System.IO.File]::ReadAllText($f.FullName).TrimEnd("`n") | Should -BeExactly $inner.TrimEnd("`n")
        }
    }
    It 'holds only crypted passwords and no local paths' {
        foreach ($f in Get-ChildItem $script:Ex -Recurse -File | Where-Object Extension -ne '.iso') {
            $t = [System.IO.File]::ReadAllText($f.FullName)
            $t | Should -Not -Match '"isPasswordCrypted":\s*false' -Because $f.Name
            $t | Should -Not -Match '(/Users/|/private/|/home/)' -Because $f.Name
        }
    }
}
