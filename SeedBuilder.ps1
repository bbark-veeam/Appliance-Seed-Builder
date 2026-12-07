#requires -Version 5.1
<#
.SYNOPSIS
    Veeam Appliance Seed Builder: builds one cloud-init seed ISO per appliance for unattended
    deployment of Veeam 13.2+ appliances from the stock ISO.
.DESCRIPTION
    Start it with Launch-SeedBuilder.cmd. Every check and the build itself run through the
    Appliance.Seed module next to this script.
#>
[CmdletBinding()]
param([switch]$SelfTest)
$ErrorActionPreference = 'Stop'

if (-not (($PSVersionTable.PSEdition -eq 'Desktop') -or $IsWindows)) { throw 'The Seed Builder needs Windows.' }
if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    throw 'Start the Seed Builder with Launch-SeedBuilder.cmd (it needs powershell.exe -STA).'
}

$script:ModulePath = Join-Path (Join-Path $PSScriptRoot 'Appliance.Seed') 'Appliance.Seed.psd1'
Import-Module $script:ModulePath -Force
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$kitVersion = try { (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'VERSION') -ErrorAction Stop | Select-Object -First 1).Trim() } catch { '' }
$docsRoot = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'Veeam Appliance Seed Builder'
$script:ProfilesDir = Join-Path $docsRoot 'Profiles'
$script:DefaultOutput = Join-Path $docsRoot 'Seeds'
$script:Job = $null
$script:LastRun = $null
$script:ProfileFile = $null

$gray = [System.Drawing.Color]::DimGray
$red = [System.Drawing.Color]::Firebrick
$green = [System.Drawing.Color]::ForestGreen

# ---- control helpers --------------------------------------------------------
function New-Ctl {
    param([string]$Type, $Parent, [int]$X, [int]$Y, [int]$W, [int]$H, [string]$Text)
    $c = New-Object "System.Windows.Forms.$Type"
    $c.SetBounds($X, $Y, $W, $H)
    if ($PSBoundParameters.ContainsKey('Text')) { $c.Text = $Text }
    $Parent.Controls.Add($c)
    return $c
}
function New-Lbl { param($Parent, [int]$X, [int]$Y, [int]$W, [string]$Text, $Color)
    $l = New-Ctl Label $Parent $X ($Y + 3) $W 18 $Text
    if ($Color) { $l.ForeColor = $Color }
    return $l
}
function New-Pw { param($Parent, [int]$X, [int]$Y, [int]$W)
    $t = New-Ctl TextBox $Parent $X $Y $W 22
    $t.UseSystemPasswordChar = $true
    return $t
}
function Show-Message { param([string]$Text, [string]$Title = 'Seed Builder', [string]$Icon = 'Warning')
    [void][System.Windows.Forms.MessageBox]::Show($form, $Text, $Title, 'OK', $Icon)
}
function Add-Log { param([string]$Text) $txtLog.AppendText($Text + "`r`n") }
function Set-Status { param([string]$Text, $Color = [System.Drawing.SystemColors]::ControlText)
    $lblStatus.Text = $Text; $lblStatus.ForeColor = $Color
}

# ---- the form ---------------------------------------------------------------
$form = New-Object System.Windows.Forms.Form
$form.Text = 'Veeam Appliance Seed Builder' + $(if ($kitVersion) { "  (v$kitVersion)" } else { '' })
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'; $form.MaximizeBox = $false
$form.AutoScroll = $true
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$tip = New-Object System.Windows.Forms.ToolTip
$tip.AutoPopDelay = 20000

$W = 1000
New-Lbl $form 16 6 960 'Community tool - NOT an official Veeam product. Builds a seed ISO per appliance for Veeam 13.2+ (stock VIA or VSA ISO).' $gray | Out-Null

# Profile row
New-Lbl $form 16 32 90 'Profile name:' | Out-Null
$txtName = New-Ctl TextBox $form 110 32 220 22 'site1-proxies'
$tip.SetToolTip($txtName, "Names the run folder and the saved profile. Letters, digits, '.', '_' and '-' (max 40).")
$btnLoad = New-Ctl Button $form 344 31 110 24 'Load profile...'
$btnSave = New-Ctl Button $form 460 31 110 24 'Save profile...'
$lblProfileFile = New-Lbl $form 580 32 400 'Settings not saved yet (passwords are never saved).' $gray
$lblProfileFile.AutoEllipsis = $true
function Set-ProfileLabel { param([string]$Verb, [string]$Path)
    $lblProfileFile.Text = "${Verb}: $([System.IO.Path]::GetFileName($Path))"
    $tip.SetToolTip($lblProfileFile, $Path)
}

# ---- left column: appliance + network ----
$grpApp = New-Ctl GroupBox $form 16 62 476 88 'Appliance'
New-Lbl $grpApp 12 22 90 'Appliance:' | Out-Null
$cboRole = New-Ctl ComboBox $grpApp 110 22 350 22
$cboRole.DropDownStyle = 'DropDownList'
[void]$cboRole.Items.AddRange(@('Proxy (VIA)', 'Proxy with iSCSI (VIA, storage proxy)', 'Hardened Repository (VIA)', 'Backup & Replication server (VSA)', 'Enterprise Manager (VSA)'))
$tip.SetToolTip($cboRole, 'VIA roles boot the stock Veeam Infrastructure Appliance ISO; VSA roles boot the stock Veeam Software Appliance ISO.')
$cboRole.SelectedIndex = 0
New-Lbl $grpApp 12 54 90 'Disks:' | Out-Null
$cboDisk = New-Ctl ComboBox $grpApp 110 54 350 22
$cboDisk.DropDownStyle = 'DropDownList'
[void]$cboDisk.Items.AddRange(@('Separate OS and data disks', 'Single disk'))
$cboDisk.SelectedIndex = 0

$grpNet = New-Ctl GroupBox $form 16 156 476 300 'Network (shared by every appliance in this run)'
New-Lbl $grpNet 12 24 120 'Prefix length:' | Out-Null
$numPrefix = New-Ctl NumericUpDown $grpNet 140 24 60 22
$numPrefix.Minimum = 8; $numPrefix.Maximum = 30; $numPrefix.Value = 24
New-Lbl $grpNet 210 24 250 '(/24 = 255.255.255.0)' $gray | Out-Null
New-Lbl $grpNet 12 54 120 'Default gateway:' | Out-Null
$txtGw = New-Ctl TextBox $grpNet 140 54 160 22
New-Lbl $grpNet 310 54 160 'blank = per host in the list' $gray | Out-Null
New-Lbl $grpNet 12 84 120 'DNS servers:' | Out-Null
$txtDns = New-Ctl TextBox $grpNet 140 84 320 22
$tip.SetToolTip($txtDns, 'One or more IPv4 addresses, separated by commas. The first one is used for the DNS check.')
New-Lbl $grpNet 12 114 120 'DNS suffix:' | Out-Null
$txtSuffix = New-Ctl TextBox $grpNet 140 114 320 22
$tip.SetToolTip($txtSuffix, 'e.g. corp.example.com. Used for the FQDN in the DNS check and the DNS record list.')
New-Lbl $grpNet 12 146 440 'MAC address of each appliance:' | Out-Null
$rbAssign = New-Ctl RadioButton $grpNet 24 168 440 22 'Recommended MAC from each IP (set it on the VM as a Manual MAC)'
$rbManifest = New-Ctl RadioButton $grpNet 24 192 440 22 "Use the MAC column (copy each VM's MAC from the hypervisor)"
$rbAssign.Checked = $true
$tip.SetToolTip($rbAssign, 'Each appliance gets 00:50:56 + the low 22 bits of its IP. A MAC typed in the list overrides it for that row.')
New-Lbl $grpNet 12 222 450 'MACs already in use (optional, checked for duplicates):' | Out-Null
$txtExisting = New-Ctl TextBox $grpNet 24 246 350 22
$btnExisting = New-Ctl Button $grpNet 380 245 80 24 'Browse...'
$tip.SetToolTip($txtExisting, "CSV with a MacAddress column, or one MAC per line. For example, from your own PowerCLI session:`r`nGet-VM | Get-NetworkAdapter | Select-Object Parent, Name, MacAddress | Export-Csv existing-macs.csv")
New-Lbl $grpNet 24 272 440 'PowerCLI export: hover over the box for the command.' $gray | Out-Null

# ---- right column: time + accounts ----
$grpTime = New-Ctl GroupBox $form 508 62 476 88 'Time'
New-Lbl $grpTime 12 22 100 'NTP servers:' | Out-Null
$txtNtp = New-Ctl TextBox $grpTime 120 22 340 22
$tip.SetToolTip($txtNtp, 'IP addresses or DNS names, separated by commas. Blank = the appliance default.')
$chkSync = New-Ctl CheckBox $grpTime 120 52 340 22 'Sync time at first boot'
$chkSync.Checked = $true

$grpAcct = New-Ctl GroupBox $form 508 156 476 300 'Accounts (passwords are hashed into the seeds, never saved)'
New-Lbl $grpAcct 12 24 120 'veeamadmin:' | Out-Null
$txtAdminPw = New-Pw $grpAcct 140 24 200
New-Lbl $grpAcct 346 24 120 'password' $gray | Out-Null
$txtAdminPw2 = New-Pw $grpAcct 140 50 200
New-Lbl $grpAcct 346 50 120 'confirm' $gray | Out-Null
$lblAdminMsg = New-Lbl $grpAcct 140 74 330 ''
$chkAdminTemp = New-Ctl CheckBox $grpAcct 140 94 160 22 'Temporary password'
$chkAdminMfa = New-Ctl CheckBox $grpAcct 310 94 150 22 'MFA'
$tip.SetToolTip($chkAdminTemp, 'The appliance forces a password change at first sign-in.')
$tip.SetToolTip($chkAdminMfa, 'Permanent password: the MFA key is in this run''s secrets.json. Temporary: MFA is set up at first sign-in.')

$chkSo = New-Ctl CheckBox $grpAcct 12 128 300 22 'Security Officer (veeamso)'
$chkSo.Checked = $true
$txtSoPw = New-Pw $grpAcct 140 154 200
New-Lbl $grpAcct 346 154 120 'password' $gray | Out-Null
$txtSoPw2 = New-Pw $grpAcct 140 180 200
New-Lbl $grpAcct 346 180 120 'confirm' $gray | Out-Null
$lblSoMsg = New-Lbl $grpAcct 140 204 330 ''
$chkSoTemp = New-Ctl CheckBox $grpAcct 140 224 320 22 'Temporary password (MFA is always on)'

$chkReuse = New-Ctl CheckBox $grpAcct 12 252 450 22 "Reuse MFA keys and recovery token from an earlier run's secrets.json"
$txtSecrets = New-Ctl TextBox $grpAcct 30 274 344 22
$btnSecrets = New-Ctl Button $grpAcct 380 273 80 24 'Browse...'
$grpAcct.Height = 306

# ---- host grid ----
$grpHosts = New-Ctl GroupBox $form 16 464 968 270 'Appliances (one row per VM)'
$btnImport = New-Ctl Button $grpHosts 12 20 100 24 'Import CSV...'
$btnExport = New-Ctl Button $grpHosts 118 20 100 24 'Export CSV...'
$btnRemove = New-Ctl Button $grpHosts 224 20 120 24 'Remove selected'
$btnClear = New-Ctl Button $grpHosts 350 20 70 24 'Clear'
New-Lbl $grpHosts 432 21 520 'Type rows, or paste from Excel with Ctrl+V (with or without a header row).' $gray | Out-Null
$grid = New-Ctl DataGridView $grpHosts 12 50 944 210
$grid.AllowUserToAddRows = $true
$grid.AllowUserToResizeRows = $false
$grid.RowHeadersWidth = 28
$grid.SelectionMode = 'CellSelect'
$grid.BackgroundColor = [System.Drawing.SystemColors]::Window
$grid.ColumnHeadersHeightSizeMode = 'AutoSize'
$script:GridCols = @(
    @{ Key = 'vm_name'; Head = 'VM name'; W = 150; Tip = 'Name of the VM in the hypervisor. Blank = the hostname.' }
    @{ Key = 'hostname'; Head = 'Hostname *'; W = 130; Tip = 'Appliance hostname (letters, digits, hyphens).' }
    @{ Key = 'ip'; Head = 'IP address *'; W = 120; Tip = 'IPv4 address, optionally with /prefix to override the profile prefix length.' }
    @{ Key = 'gateway'; Head = 'Gateway'; W = 100; Tip = 'Blank = the default gateway above.' }
    @{ Key = 'dns'; Head = 'DNS'; W = 120; Tip = 'Blank = the DNS servers above. Several: separate with ;' }
    @{ Key = 'mac'; Head = 'MAC (override)'; W = 125; Tip = 'Recommended-MAC mode: optional override for this row. MAC-column mode: required.' }
    @{ Key = 'use'; Head = 'MAC to set'; W = 115; Tip = 'The MAC this seed matches. Filled in by Validate.' }
    @{ Key = 'check'; Head = 'Check'; W = 52; Tip = 'Filled in by Validate. Hover over a problem cell for the reason.' }
)
foreach ($c in $script:GridCols) {
    $col = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $col.Name = $c.Key; $col.HeaderText = $c.Head; $col.Width = $c.W; $col.ToolTipText = $c.Tip
    $col.SortMode = 'NotSortable'
    if ($c.Key -eq 'use' -or $c.Key -eq 'check') {
        $col.ReadOnly = $true
        $col.DefaultCellStyle.BackColor = [System.Drawing.SystemColors]::Control
    }
    [void]$grid.Columns.Add($col)
}
$script:EditCols = @('vm_name', 'hostname', 'ip', 'gateway', 'dns', 'mac')

# ---- output + actions ----
$pnl = New-Object System.Windows.Forms.Panel
$pnl.SetBounds(0, 740, $W, 230)
$form.Controls.Add($pnl)
New-Lbl $pnl 16 4 100 'Output folder:' | Out-Null
$txtOut = New-Ctl TextBox $pnl 120 4 520 22 $script:DefaultOutput
$btnOut = New-Ctl Button $pnl 646 3 80 24 'Browse...'
$chkDns = New-Ctl CheckBox $pnl 740 4 240 22 'Check DNS A records first'
$chkDns.Checked = $true
$tip.SetToolTip($chkDns, 'Looks up each FQDN on the first DNS server. A missing record is a warning: first boot stalls ~5-6 min without it.')
$btnValidate = New-Ctl Button $pnl 16 36 110 32 'Validate'
$btnBuild = New-Ctl Button $pnl 134 36 150 32 'Build seed ISOs'
$btnBuild.Font = New-Object System.Drawing.Font('Segoe UI', 10, [System.Drawing.FontStyle]::Bold)
$btnOpen = New-Ctl Button $pnl 292 36 130 32 'Open run folder'
$btnReport = New-Ctl Button $pnl 430 36 110 32 'Open report'
$btnOpen.Enabled = $false; $btnReport.Enabled = $false
$lblStatus = New-Lbl $pnl 552 43 430 'Fill in the settings and the appliance list, then Validate.'
$txtLog = New-Ctl TextBox $pnl 16 76 968 146
$txtLog.Multiline = $true; $txtLog.ReadOnly = $true; $txtLog.ScrollBars = 'Vertical'
$txtLog.BackColor = [System.Drawing.Color]::White
$txtLog.Font = New-Object System.Drawing.Font('Consolas', 9)

function Set-FormFit {
    $needed = $pnl.Top + $pnl.Height + 8
    $wa = [System.Windows.Forms.Screen]::FromControl($form).WorkingArea
    $maxH = [Math]::Max(500, $wa.Height - 48)
    if ($needed -gt $maxH) {
        $form.ClientSize = New-Object System.Drawing.Size(($W + [System.Windows.Forms.SystemInformation]::VerticalScrollBarWidth), $maxH)
    } else {
        $form.ClientSize = New-Object System.Drawing.Size($W, $needed)
    }
}
Set-FormFit

# ---- settings <-> profile -----------------------------------------------------
function Get-ProfileDocument {
    $i = $cboRole.SelectedIndex
    $a = @{
        Name = $txtName.Text; Product = @('via', 'via', 'via', 'vbr', 'em')[$i]; Role = $(if ($i -eq 2) { 'veeam-lhr' } else { 'vbproxy' })
        Iscsi = ($i -eq 1); SingleDisk = ($i -le 2 -and $cboDisk.SelectedIndex -eq 1)
        PrefixLength = [int]$numPrefix.Value; Gateway = $txtGw.Text; Dns = @($txtDns.Text); DnsSuffix = $txtSuffix.Text
        MacSource = $(if ($rbAssign.Checked) { 'assign' } else { 'manifest' })
        NtpServers = @($txtNtp.Text); NtpRunSync = $chkSync.Checked
        VeeamAdminMfa = $chkAdminMfa.Checked; VeeamAdminTemp = $chkAdminTemp.Checked
        VeeamSoEnabled = $chkSo.Checked; VeeamSoTemp = $chkSoTemp.Checked
    }
    return (New-ApplianceProfileDocument @a)
}

function Set-FormFromProfile {
    param($P)
    $txtName.Text = $P.Name
    $cboRole.SelectedIndex = $(if ($P.Product -eq 'vbr') { 3 } elseif ($P.Product -eq 'em') { 4 } elseif ($P.Role -eq 'veeam-lhr') { 2 } elseif ($P.Iscsi) { 1 } else { 0 })
    $cboDisk.SelectedIndex = $(if ($P.SingleDisk) { 1 } else { 0 })
    $numPrefix.Value = [Math]::Min(30, [Math]::Max(8, [int]$P.Network.PrefixLength))
    $txtGw.Text = [string]$P.Network.Gateway
    $txtDns.Text = (@($P.Network.Dns) -join ', ')
    $txtSuffix.Text = [string]$P.Network.DnsSuffix
    if ($P.MacSource -eq 'assign') { $rbAssign.Checked = $true } else { $rbManifest.Checked = $true }
    if ($P.Ntp) { $txtNtp.Text = (@($P.Ntp.Servers) -join ', '); $chkSync.Checked = [bool]$P.Ntp.RunSync }
    else { $txtNtp.Text = ''; $chkSync.Checked = $true }
    $chkSo.Checked = [bool]$P.VeeamSo.IsEnabled
    $chkSoTemp.Checked = [bool]$P.VeeamSo.IsTempPassword
    $chkAdminTemp.Checked = [bool]$P.VeeamAdmin.IsTempPassword
    $chkAdminMfa.Checked = [bool]$P.VeeamAdmin.IsMfaEnabled
    Update-Rules
}

# ---- grid helpers ---------------------------------------------------------------
function Get-GridRows {
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($r in $grid.Rows) {
        if ($r.IsNewRow) { continue }
        $h = @{}
        foreach ($k in $script:EditCols) { $h[$k] = [string]$r.Cells[$k].Value }
        $rows.Add($h)
    }
    return , $rows.ToArray()
}

function Add-GridRow {
    param([hashtable]$Values)
    $i = $grid.Rows.Add()
    foreach ($k in $script:EditCols) { if ($Values.ContainsKey($k)) { $grid.Rows[$i].Cells[$k].Value = [string]$Values[$k] } }
}

function Clear-GridChecks {
    foreach ($r in $grid.Rows) {
        if ($r.IsNewRow) { continue }
        $r.Cells['use'].Value = $null; $r.Cells['check'].Value = $null
        foreach ($c in $r.Cells) { $c.ToolTipText = ''; $c.Style.BackColor = [System.Drawing.Color]::Empty }
    }
}

$script:HeaderAliases = @{
    'vm_name' = 'vm_name'; 'vm' = 'vm_name'; 'vm name' = 'vm_name'; 'vmname' = 'vm_name'
    'hostname' = 'hostname'; 'host' = 'hostname'; 'host name' = 'hostname'
    'ip' = 'ip'; 'ip address' = 'ip'; 'ipaddress' = 'ip'; 'address' = 'ip'
    'gateway' = 'gateway'; 'dns' = 'dns'; 'mac' = 'mac'; 'mac address' = 'mac'; 'macaddress' = 'mac'
}

function Invoke-GridPaste {
    param([string]$Text)
    if (-not $PSBoundParameters.ContainsKey('Text')) { $Text = [System.Windows.Forms.Clipboard]::GetText() }
    if ([string]::IsNullOrWhiteSpace($Text)) { return }
    $lines = @($Text -split "`r`n|`r|`n" | Where-Object { $_.Trim() })
    if ($lines.Count -eq 0) { return }
    $sep = if ($lines[0].Contains("`t")) { "`t" } else { ',' }
    $cells = { param([string]$Line) @($Line.Split($sep) | ForEach-Object { $_.Trim().Trim('"') }) }

    $first = & $cells $lines[0]
    $map = @($first | ForEach-Object { $script:HeaderAliases[$_.ToLowerInvariant()] })
    if ((@($map) -contains 'hostname') -and (@($map) -contains 'ip')) {
        if ($lines.Count -lt 2) { return }
        foreach ($l in $lines[1..($lines.Count - 1)]) {
            $v = & $cells $l; $h = @{}
            for ($i = 0; $i -lt [Math]::Min($v.Count, $map.Count); $i++) { if ($map[$i]) { $h[$map[$i]] = $v[$i] } }
            Add-GridRow $h
        }
        return
    }
    $startRow = if ($grid.CurrentCell) { $grid.CurrentCell.RowIndex } else { 0 }
    $startCol = if ($grid.CurrentCell) { [Math]::Max(0, [array]::IndexOf($script:EditCols, $grid.Columns[$grid.CurrentCell.ColumnIndex].Name)) } else { 0 }
    for ($li = 0; $li -lt $lines.Count; $li++) {
        $ri = $startRow + $li
        while ($ri -ge ($grid.Rows.Count - 1)) { [void]$grid.Rows.Add() }
        $v = & $cells $lines[$li]
        for ($ci = 0; $ci -lt $v.Count; $ci++) {
            $k = $startCol + $ci
            if ($k -lt $script:EditCols.Count) { $grid.Rows[$ri].Cells[$script:EditCols[$k]].Value = $v[$ci] }
        }
    }
}

# ---- rules + live checks ----------------------------------------------------------
function Update-Rules {
    $isHr = ($cboRole.SelectedIndex -eq 2)
    if ($cboRole.SelectedIndex -ge 3) {
        $cboDisk.SelectedIndex = 0; $cboDisk.Enabled = $false
        $tip.SetToolTip($cboDisk, 'The Veeam Software Appliance always uses separate OS and data disks.')
    } else { $cboDisk.Enabled = $true; $tip.SetToolTip($cboDisk, '') }
    if ($isHr -and -not $chkSo.Checked) {
        $chkAdminMfa.Checked = $true; $chkAdminMfa.Enabled = $false
        $tip.SetToolTip($chkAdminMfa, 'A Hardened Repository without a Security Officer requires veeamadmin MFA.')
    } else { $chkAdminMfa.Enabled = $true }
    foreach ($c in $txtSoPw, $txtSoPw2, $chkSoTemp) { $c.Enabled = $chkSo.Checked }
    $txtSecrets.Enabled = $chkReuse.Checked; $btnSecrets.Enabled = $chkReuse.Checked
    $txtExisting.Enabled = $rbAssign.Checked; $btnExisting.Enabled = $rbAssign.Checked
    $grid.Columns['mac'].HeaderText = $(if ($rbAssign.Checked) { 'MAC (override)' } else { 'MAC *' })
    Update-PasswordChecks | Out-Null
}

function Test-OnePassword {
    param($Box, $Confirm, $Label, [string]$Other)
    $pw = $Box.Text
    if (-not $pw) { $Label.Text = 'required'; $Label.ForeColor = $gray; return $false }
    $needs = @(Test-AppliancePassword $pw)
    if ($needs.Count -gt 0) { $Label.Text = 'needs: ' + ($needs -join ', '); $Label.ForeColor = $red; return $false }
    if ($Other -and $pw -ceq $Other) { $Label.Text = 'must differ from the veeamadmin password'; $Label.ForeColor = $red; return $false }
    if ($pw -cne $Confirm.Text) { $Label.Text = $(if ($Confirm.Text) { 'the passwords do not match' } else { 'confirm the password' }); $Label.ForeColor = $red; return $false }
    $Label.Text = 'OK'; $Label.ForeColor = $green
    return $true
}

function Update-PasswordChecks {
    $a = Test-OnePassword $txtAdminPw $txtAdminPw2 $lblAdminMsg $null
    $s = $true
    if ($chkSo.Checked) { $s = Test-OnePassword $txtSoPw $txtSoPw2 $lblSoMsg $txtAdminPw.Text } else { $lblSoMsg.Text = '' }
    $ok = ($a -and $s)
    $btnBuild.Enabled = ($ok -and -not $script:Job)
    return $ok
}

# ---- validate ----------------------------------------------------------------------
function Get-RunInputs {
    $doc = Get-ProfileDocument
    $rows = Get-GridRows
    return [pscustomobject]@{
        Document = $doc
        Rows = $rows
        Manifest = (ConvertTo-ApplianceManifest -Rows $rows)
        Existing = $(if ($rbAssign.Checked -and $txtExisting.Text.Trim()) { $txtExisting.Text.Trim() } else { $null })
        Secrets = $(if ($chkReuse.Checked) { $txtSecrets.Text.Trim() } else { $null })
    }
}

function Invoke-Validate {
    Clear-GridChecks
    $in = Get-RunInputs
    if ($chkReuse.Checked -and -not $in.Secrets) {
        Add-Log 'Problem: choose the secrets.json to reuse, or untick "Reuse MFA keys".'
        return $null
    }
    $r = Test-ApplianceSeedRun -ApplianceProfile $in.Document -Manifest $in.Manifest -ExistingMacsPath $in.Existing -SecretsPath $in.Secrets
    foreach ($h in $r.Hosts) {
        $row = $grid.Rows[$h.Line - 2]
        $row.Cells['use'].Value = $h.Mac
        $row.Cells['check'].Value = 'OK'; $row.Cells['check'].Style.ForeColor = $green
    }
    $bad = [System.Drawing.Color]::MistyRose
    foreach ($e in $r.Errors) {
        $lines = @()
        if ($e -match '^manifest line (\d+)') { $lines = @([int]$Matches[1]) }
        elseif ($e -match 'on manifest lines ([\d, ]+)') { $lines = @($Matches[1].Split(',') | ForEach-Object { [int]$_.Trim() }) }
        foreach ($n in $lines) {
            $i = $n - 2
            if ($i -lt 0 -or $i -ge $grid.Rows.Count) { continue }
            $c = $grid.Rows[$i].Cells['check']
            $c.Value = 'fix'; $c.Style.ForeColor = $red; $c.Style.BackColor = $bad
            $c.ToolTipText = (@($c.ToolTipText, $e) | Where-Object { $_ }) -join "`r`n"
            $grid.Rows[$i].Cells['use'].Value = $null
        }
    }
    return [pscustomobject]@{ Result = $r; Inputs = $in }
}

function Write-Findings {
    param($R, [bool]$PasswordsOk)
    if (-not $PasswordsOk) { Add-Log 'Problem: the passwords are not ready (see the Accounts box).' }
    foreach ($e in $R.Errors) { Add-Log "Problem: $e" }
    foreach ($w in $R.Warnings) { Add-Log "Warning: $w" }
}

$btnValidate.Add_Click({
    $txtLog.Clear()
    $v = Invoke-Validate
    if (-not $v) { Set-Status 'Fix the problems listed below.' $red; return }
    $pwOk = Update-PasswordChecks
    Write-Findings $v.Result $pwOk
    $n = @($v.Result.Hosts).Count
    if ($v.Result.Valid -and $pwOk) {
        Add-Log "Ready: $n appliance(s). MAC to set is filled in for each row."
        if ($v.Result.SecretsSource -and $v.Result.SecretsSource -ne 'generated') { Add-Log "MFA keys and recovery token will be reused from $($v.Result.SecretsSource)." }
        Set-Status "Ready to build $n seed ISO(s)." $green
    } elseif ($v.Result.Valid) {
        Set-Status 'The list is valid; finish the passwords.' $red
    } else {
        Set-Status "$(@($v.Result.Errors).Count) problem(s) to fix (rows marked 'fix'; hover for details)." $red
    }
})

# ---- build (background runspace) ---------------------------------------------------
function ConvertTo-Secure {
    param([string]$Text)
    $s = New-Object System.Security.SecureString
    foreach ($ch in $Text.ToCharArray()) { $s.AppendChar($ch) }
    $s.MakeReadOnly()
    return $s
}

function Set-Busy {
    param([bool]$Busy)
    foreach ($c in $grpApp, $grpNet, $grpTime, $grpAcct, $grpHosts, $txtName, $btnLoad, $btnSave, $txtOut, $btnOut, $chkDns, $btnValidate) { $c.Enabled = -not $Busy }
    $btnBuild.Enabled = $false
    if (-not $Busy) { Update-PasswordChecks | Out-Null }
}

$BuildScript = {
    param($ModulePath, $Document, $Rows, $Options)
    $ErrorActionPreference = 'Stop'
    Import-Module $ModulePath -Force
    $p = @{ ApplianceProfile = $Document; Manifest = (ConvertTo-ApplianceManifest -Rows $Rows) }
    foreach ($k in $Options.Keys) { $p[$k] = $Options[$k] }
    New-ApplianceSeeds @p
}

function Get-BuildConfirmText {
    param([int]$Count)
    $iso = $(if ($cboRole.SelectedIndex -ge 3) { 'Veeam Software Appliance' } else { 'Veeam Infrastructure Appliance' })
    return "Build $Count seed ISO(s) for:`r`n`r`n    $($cboRole.SelectedItem)`r`n`r`nThe seed decides what each appliance installs. Boot them from the stock $iso ISO."
}

$btnBuild.Add_Click({
    $txtLog.Clear()
    if (-not (Update-PasswordChecks)) { Set-Status 'Finish the passwords first.' $red; return }
    $v = Invoke-Validate
    if (-not $v -or -not $v.Result.Valid) {
        if ($v) { Write-Findings $v.Result $true }
        Set-Status 'Nothing was built: fix the problems listed below.' $red
        return
    }
    foreach ($w in $v.Result.Warnings) { Add-Log "Warning: $w" }
    if ([System.Windows.Forms.MessageBox]::Show($form, (Get-BuildConfirmText @($v.Result.Hosts).Count), 'Build seed ISOs', 'OKCancel', 'Question') -ne 'OK') {
        Set-Status 'Build cancelled.'
        return
    }
    $opts = @{ VeeamAdminPassword = (ConvertTo-Secure $txtAdminPw.Text); OutputPath = $txtOut.Text.Trim() }
    if ($chkSo.Checked) { $opts.VeeamSoPassword = (ConvertTo-Secure $txtSoPw.Text) }
    if ($v.Inputs.Existing) { $opts.ExistingMacsPath = $v.Inputs.Existing }
    if ($v.Inputs.Secrets) { $opts.SecretsPath = $v.Inputs.Secrets }
    if ($chkDns.Checked) { $opts.CheckDns = $true }

    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = 'STA'
    $rs.Open()
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript($BuildScript.ToString()).AddArgument($script:ModulePath).AddArgument($v.Inputs.Document).AddArgument($v.Inputs.Rows).AddArgument($opts)
    $script:Job = [pscustomobject]@{ PS = $ps; RS = $rs; Handle = $ps.BeginInvoke(); Count = @($v.Result.Hosts).Count }
    $script:LastRun = $null
    $btnOpen.Enabled = $false; $btnReport.Enabled = $false
    Set-Busy $true
    Set-Status "Building $($script:Job.Count) seed ISO(s)..."
    Add-Log "Building $($script:Job.Count) seed ISO(s)..."
    $timer.Start()
})

function Complete-Build {
    $job = $script:Job
    $timer.Stop()
    $out = $null; $err = $null
    try { $out = @($job.PS.EndInvoke($job.Handle)) } catch { $err = $_.Exception }
    if (-not $err -and $job.PS.Streams.Error.Count -gt 0) { $err = $job.PS.Streams.Error[0].Exception }
    $job.PS.Dispose(); $job.RS.Dispose()
    $script:Job = $null
    Set-Busy $false
    if ($err) {
        while ($err.InnerException -and $err -is [System.Management.Automation.MethodInvocationException]) { $err = $err.InnerException }
        Add-Log "FAILED: $($err.Message)"
        Add-Log 'Nothing was kept: a failed run removes its own folder.'
        Set-Status 'The build failed; see below.' $red
        return
    }
    $r = $out | Select-Object -Last 1
    $script:LastRun = $r
    Add-Log ''
    Add-Log "Done. Run folder: $($r.RunFolder)"
    foreach ($h in $r.Hosts) { Add-Log ("  {0,-24} {1,-18} MAC {2}  ISO {3}" -f $h.VmName, $h.Cidr, $h.Mac, $h.IsoName) }
    if ($r.SecretsFile) { Add-Log "Secrets file (MFA keys / recovery token, keep it access-controlled): $($r.SecretsFile)" }
    foreach ($w in $r.Warnings) { Add-Log "Warning: $w" }
    Add-Log 'Next steps are in run-report.txt. Delete the seed ISOs from the datastores once the appliances are deployed.'
    $btnOpen.Enabled = $true; $btnReport.Enabled = $true
    foreach ($t in $txtAdminPw, $txtAdminPw2, $txtSoPw, $txtSoPw2) { $t.Clear() }
    Update-PasswordChecks | Out-Null
    Set-Status "Built $(@($r.Hosts).Count) seed ISO(s). Passwords cleared." $green
}

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 300
$timer.Add_Tick({
    $job = $script:Job
    if (-not $job) { $timer.Stop(); return }
    if ($job.PS.Streams.Progress.Count -gt 0) {
        $last = $job.PS.Streams.Progress[$job.PS.Streams.Progress.Count - 1]
        if ($last.StatusDescription -and $last.RecordType -ne 'Completed') { Set-Status "Building: $($last.StatusDescription)" }
    }
    if ($job.Handle.IsCompleted) { Complete-Build }
})

# ---- file dialogs --------------------------------------------------------------------
function Get-StartDir { param([string]$Dir)
    try { if (-not (Test-Path -LiteralPath $Dir)) { New-Item -ItemType Directory -Path $Dir -Force | Out-Null }; return $Dir }
    catch { return [Environment]::GetFolderPath('MyDocuments') }
}

$btnLoad.Add_Click({
    $d = New-Object System.Windows.Forms.OpenFileDialog
    $d.Filter = 'Seed Builder profile (*.json)|*.json'; $d.InitialDirectory = Get-StartDir $script:ProfilesDir
    if ($d.ShowDialog($form) -ne 'OK') { return }
    try {
        $p = Import-ApplianceProfile $d.FileName
        Set-FormFromProfile $p
        $script:ProfileFile = $d.FileName
        Set-ProfileLabel 'Loaded' $d.FileName
        Set-Status 'Profile loaded. Enter the passwords; they are never saved.'
    } catch { Show-Message ("This profile cannot be used:`r`n`r`n" + $_.Exception.Message) }
})

$btnSave.Add_Click({
    $d = New-Object System.Windows.Forms.SaveFileDialog
    $d.Filter = 'Seed Builder profile (*.json)|*.json'; $d.InitialDirectory = Get-StartDir $script:ProfilesDir
    $d.FileName = "$($txtName.Text.Trim()).json"; $d.OverwritePrompt = $true
    if ($d.ShowDialog($form) -ne 'OK') { return }
    try {
        $f = Export-ApplianceProfile -Document (Get-ProfileDocument) -Path $d.FileName
        $script:ProfileFile = $f
        Set-ProfileLabel 'Saved' $f
    } catch { Show-Message ("The settings were not saved:`r`n`r`n" + $_.Exception.Message) }
})

$btnImport.Add_Click({
    $d = New-Object System.Windows.Forms.OpenFileDialog
    $d.Filter = 'CSV (*.csv)|*.csv|All files (*.*)|*.*'; $d.InitialDirectory = Get-StartDir $script:ProfilesDir
    if ($d.ShowDialog($form) -ne 'OK') { return }
    try {
        $m = Import-ApplianceManifest $d.FileName
        $unknown = @($m.Columns | Where-Object { $script:EditCols -notcontains $_ })
        if ($unknown.Count) { throw "Unknown column(s): $($unknown -join ', '). Allowed: $($script:EditCols -join ', ')." }
        if ($grid.Rows.Count -gt 1) {
            $ans = [System.Windows.Forms.MessageBox]::Show($form, "Replace the current list?`r`n`r`nYes = replace, No = add to it.", 'Import CSV', 'YesNoCancel', 'Question')
            if ($ans -eq 'Cancel') { return }
            if ($ans -eq 'Yes') { $grid.Rows.Clear() }
        }
        foreach ($r in $m.Rows) {
            $h = @{}
            foreach ($k in $script:EditCols) { if ($m.Columns -contains $k) { $h[$k] = [string]$r.$k } }
            Add-GridRow $h
        }
        Clear-GridChecks
        Set-Status "Imported $(@($m.Rows).Count) row(s). Validate to check them."
    } catch { Show-Message ("The CSV was not imported:`r`n`r`n" + $_.Exception.Message) }
})

$btnExport.Add_Click({
    $d = New-Object System.Windows.Forms.SaveFileDialog
    $d.Filter = 'CSV (*.csv)|*.csv'; $d.InitialDirectory = Get-StartDir $script:ProfilesDir
    $d.FileName = "$($txtName.Text.Trim())-hosts.csv"; $d.OverwritePrompt = $true
    if ($d.ShowDialog($form) -ne 'OK') { return }
    try { $f = Export-ApplianceManifest -Rows (Get-GridRows) -Path $d.FileName; Set-Status "Saved the list to $f" }
    catch { Show-Message ("The list was not saved:`r`n`r`n" + $_.Exception.Message) }
})

$btnRemove.Add_Click({
    $idx = @($grid.SelectedCells | ForEach-Object { $_.RowIndex } | Sort-Object -Unique -Descending)
    foreach ($i in $idx) { if (-not $grid.Rows[$i].IsNewRow) { $grid.Rows.RemoveAt($i) } }
    Clear-GridChecks
})
$btnClear.Add_Click({
    if ($grid.Rows.Count -le 1) { return }
    if ([System.Windows.Forms.MessageBox]::Show($form, 'Remove every row from the list?', 'Clear', 'YesNo', 'Question') -eq 'Yes') { $grid.Rows.Clear() }
})

$browseFile = {
    param($Box, [string]$Filter)
    $d = New-Object System.Windows.Forms.OpenFileDialog
    $d.Filter = $Filter
    if ($Box.Text -and (Test-Path -LiteralPath (Split-Path -Parent $Box.Text) -ErrorAction SilentlyContinue)) { $d.InitialDirectory = Split-Path -Parent $Box.Text }
    if ($d.ShowDialog($form) -eq 'OK') { $Box.Text = $d.FileName }
}
$btnExisting.Add_Click({ & $browseFile $txtExisting 'CSV or text (*.csv;*.txt)|*.csv;*.txt|All files (*.*)|*.*' })
$btnSecrets.Add_Click({ & $browseFile $txtSecrets 'secrets.json|secrets.json|JSON (*.json)|*.json' })
$btnOut.Add_Click({
    $d = New-Object System.Windows.Forms.FolderBrowserDialog
    $d.Description = 'Folder for the run folders (each run gets its own, current user only)'
    if (Test-Path -LiteralPath $txtOut.Text -ErrorAction SilentlyContinue) { $d.SelectedPath = $txtOut.Text }
    if ($d.ShowDialog($form) -eq 'OK') { $txtOut.Text = $d.SelectedPath }
})
$btnOpen.Add_Click({ if ($script:LastRun) { Start-Process explorer.exe -ArgumentList ('"' + $script:LastRun.RunFolder + '"') } })
$btnReport.Add_Click({ if ($script:LastRun) { Start-Process notepad.exe -ArgumentList ('"' + $script:LastRun.Report + '"') } })

# ---- events --------------------------------------------------------------------------
foreach ($c in $cboRole) { $c.Add_SelectedIndexChanged({ Update-Rules }) }
foreach ($c in $chkSo, $chkReuse, $rbAssign, $rbManifest) { $c.Add_CheckedChanged({ Update-Rules }) }
foreach ($c in $txtAdminPw, $txtAdminPw2, $txtSoPw, $txtSoPw2) { $c.Add_TextChanged({ Update-PasswordChecks | Out-Null }) }
$grid.Add_KeyDown({
    param($s, $e)
    if ($e.Control -and $e.KeyCode -eq 'V') { Invoke-GridPaste; $e.Handled = $true }
    elseif ($e.KeyCode -eq 'Delete' -and -not $grid.IsCurrentCellInEditMode) {
        foreach ($c in $grid.SelectedCells) { if (-not $c.ReadOnly) { $c.Value = $null } }
        $e.Handled = $true
    }
})
$script:HookedEditors = New-Object System.Collections.Generic.List[object]
$grid.Add_EditingControlShowing({
    param($s, $e)
    $ed = $e.Control
    if ($script:HookedEditors.Contains($ed)) { return }
    $script:HookedEditors.Add($ed)
    $ed.Add_KeyDown({
        param($s2, $e2)
        $isPaste = ($e2.Control -and $e2.KeyCode -eq 'V') -or ($e2.Shift -and $e2.KeyCode -eq 'Insert')
        if (-not $isPaste) { return }
        $t = [System.Windows.Forms.Clipboard]::GetText()
        if ($t -notmatch "[`t`r`n]") { return }
        $e2.SuppressKeyPress = $true; $e2.Handled = $true
        $grid.CancelEdit(); [void]$grid.EndEdit()
        Invoke-GridPaste -Text $t
    })
})
$grid.Add_CellValueChanged({ param($s, $e) if ($e.RowIndex -ge 0 -and $script:EditCols -contains $grid.Columns[$e.ColumnIndex].Name) { $grid.Rows[$e.RowIndex].Cells['check'].Value = $null; $grid.Rows[$e.RowIndex].Cells['use'].Value = $null } })
$form.Add_FormClosing({
    param($s, $e)
    if ($script:Job) {
        $ans = [System.Windows.Forms.MessageBox]::Show($form, 'A build is running. Stop it and close? A stopped run removes its own folder.', 'Seed Builder', 'YesNo', 'Warning')
        if ($ans -ne 'Yes') { $e.Cancel = $true; return }
        $timer.Stop()
        try { $script:Job.PS.Stop() } catch { }
        $script:Job.PS.Dispose(); $script:Job.RS.Dispose(); $script:Job = $null
    }
    foreach ($t in $txtAdminPw, $txtAdminPw2, $txtSoPw, $txtSoPw2) { $t.Clear() }
})

Update-Rules

if ($SelfTest) {
    $null = $form.Handle; $null = $grid.Handle
    $fail = New-Object System.Collections.Generic.List[string]
    $txtName.Text = 'selftest'; $txtGw.Text = '10.0.0.1'; $txtDns.Text = '10.0.0.3'; $txtSuffix.Text = 'lab.example'
    Add-GridRow @{ hostname = 'proxy-a'; ip = '10.0.0.75' }
    Add-GridRow @{ vm_name = 'vm-b'; hostname = 'proxy-b'; ip = '10.0.0.76'; mac = '00:50:56:00:01:76' }
    Add-GridRow @{ hostname = 'bad_name'; ip = '10.0.0.77' }
    $v = Invoke-Validate
    if ($v.Result.Valid) { $fail.Add('a bad hostname was accepted') }
    if ([string]$grid.Rows[2].Cells['check'].Value -ne 'fix') { $fail.Add('the bad row was not marked') }
    $grid.Rows.RemoveAt(2)
    $v = Invoke-Validate
    if (-not $v.Result.Valid) { $fail.Add('valid rows refused: ' + ($v.Result.Errors -join '; ')) }
    $macs = @(0, 1 | ForEach-Object { [string]$grid.Rows[$_].Cells['use'].Value }) -join ','
    if ($macs -ne '00:50:56:00:00:4b,00:50:56:00:01:76') { $fail.Add("MAC to set was '$macs'") }
    if ($btnBuild.Enabled) { $fail.Add('Build enabled without passwords') }
    $txtAdminPw.Text = 'Lab-Test-Passw0rd!x'; $txtAdminPw2.Text = 'Lab-Test-Passw0rd!x'
    $txtSoPw.Text = 'Lab-Test-Passw0rd!x'; $txtSoPw2.Text = 'Lab-Test-Passw0rd!x'
    if ($btnBuild.Enabled) { $fail.Add('Build enabled with equal passwords') }
    $txtSoPw.Text = 'Other-Passw0rd!yZq'; $txtSoPw2.Text = 'Other-Passw0rd!yZq'
    if (-not $btnBuild.Enabled) { $fail.Add('Build not enabled with valid passwords') }
    $cboRole.SelectedIndex = 2; $chkSo.Checked = $false
    if (-not $chkAdminMfa.Checked -or $chkAdminMfa.Enabled) { $fail.Add('hardened repository without veeamso did not force veeamadmin MFA') }
    $doc = Get-ProfileDocument
    $p = ConvertTo-ApplianceProfile $doc
    if ($p.Role -ne 'veeam-lhr' -or $p.VeeamSo.IsEnabled -or -not $p.VeeamAdmin.IsMfaEnabled) { $fail.Add('profile from the form is wrong') }
    $cboDisk.SelectedIndex = 1; $cboRole.SelectedIndex = 3
    if ($cboDisk.Enabled -or $cboDisk.SelectedIndex -ne 0) { $fail.Add('a VSA role did not lock separate disks') }
    $p = ConvertTo-ApplianceProfile (Get-ProfileDocument)
    if ($p.Product -ne 'vbr' -or $p.SingleDisk -or $p.Role) { $fail.Add('VBR profile from the form is wrong') }
    $cboRole.SelectedIndex = 4
    if ((ConvertTo-ApplianceProfile (Get-ProfileDocument)).Product -ne 'em') { $fail.Add('EM profile from the form is wrong') }
    $t = Get-BuildConfirmText 2
    if ($t -notmatch 'Build 2 seed ISO\(s\)' -or $t -notmatch 'Enterprise Manager \(VSA\)' -or $t -notmatch 'stock Veeam Software Appliance ISO') { $fail.Add("EM build confirmation reads '$t'") }
    Set-FormFromProfile $p
    if ($cboRole.SelectedIndex -ne 3) { $fail.Add('loading a VBR profile did not select Backup & Replication server') }
    $cboRole.SelectedIndex = 0
    if (-not $cboDisk.Enabled) { $fail.Add('Disks stayed locked after switching back to a VIA role') }
    $t = Get-BuildConfirmText 1
    if ($t -notmatch 'Proxy \(VIA\)' -or $t -notmatch 'stock Veeam Infrastructure Appliance ISO') { $fail.Add("VIA build confirmation reads '$t'") }
    $rows = Get-GridRows
    if (@($rows).Count -ne 2 -or $rows[1].vm_name -ne 'vm-b') { $fail.Add('grid rows read back wrong') }
    $grid.Rows.Clear()
    Invoke-GridPaste -Text "hostname`tip`tvm_name`r`nproxy-c`t10.0.0.80`tvm-c`rproxy-d`t10.0.0.81`t`n"
    $rows = Get-GridRows
    if (@($rows).Count -ne 2 -or $rows[0].hostname -ne 'proxy-c' -or $rows[0].ip -ne '10.0.0.80' -or $rows[0].vm_name -ne 'vm-c' -or $rows[1].hostname -ne 'proxy-d') { $fail.Add('paste with a header row went into the wrong cells') }
    $grid.Rows.Clear()
    $grid.CurrentCell = $grid.Rows[0].Cells['vm_name']
    Invoke-GridPaste -Text "vm-e`tproxy-e`t10.0.0.82`r`nvm-f`tproxy-f`t10.0.0.83"
    $rows = Get-GridRows
    if (@($rows).Count -ne 2 -or $rows[1].vm_name -ne 'vm-f' -or $rows[1].hostname -ne 'proxy-f' -or $rows[1].ip -ne '10.0.0.83') { $fail.Add('paste without a header went into the wrong cells') }
    foreach ($t in $txtAdminPw, $txtAdminPw2, $txtSoPw, $txtSoPw2) { $t.Clear() }
    $form.Dispose()
    if ($fail.Count) { foreach ($f in $fail) { Write-Output "SELFTEST FAIL: $f" }; exit 1 }
    Write-Output 'SELFTEST OK'
    exit 0
}

[void]$form.ShowDialog()
$form.Dispose()
