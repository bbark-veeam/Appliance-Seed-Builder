# Veeam Appliance Seed Builder

> **Not a Veeam product.** Independent, community/courtesy tooling: not developed, endorsed,
> or supported by Veeam Software, and provided **as-is, without warranty or support**. See
> [DISCLAIMER.md](DISCLAIMER.md) and [LICENSE](LICENSE).

Deploy Veeam appliances **unattended, at scale, from the stock Veeam ISO**: Veeam
Infrastructure Appliance (VIA) proxies and hardened repositories, and Veeam Software Appliance
(VSA) backup servers and Enterprise Manager servers.

The Seed Builder makes one small **seed ISO** per appliance. Boot each VM from the unmodified
VIA or VSA ISO with its seed ISO in a second CD drive, and the appliance installs and configures
itself with no prompts and no boot menu:

| Set from the seed | Details |
|---|---|
| Appliance | VIA: Proxy, Proxy with iSCSI (storage proxy), or Hardened Repository. VSA: Backup & Replication server, or Enterprise Manager |
| Disk layout | Separate OS and data disks, or a single disk (VIA only) |
| Identity | Hostname, static IPv4 address, prefix, gateway, DNS servers |
| Time | NTP servers, with or without a sync at first boot |
| `veeamadmin` | Password (permanent or temporary), MFA on or off |
| `veeamso` | Security Officer: enabled or not, password (permanent or temporary), MFA, recovery token |

Passwords never appear in the seeds or anywhere on disk: each seed carries only a salted
**sha512-crypt hash**, freshly salted per appliance. There is no option to store a plaintext
password.

Everything runs locally on one Windows machine. The tool never connects to vCenter, ESXi or
the appliances.

**Requires Veeam 13.2 or later** (VIA or VSA ISO). Earlier versions do not read cloud-init
seeds.

## Contents

- [Requirements](#requirements)
- [Download and verify](#download-and-verify)
- [Quick start](#quick-start)
- [Deploy the appliances](#deploy-the-appliances)
- [Settings reference](#settings-reference)
- [What a run produces](#what-a-run-produces)
- [Security](#security)
- [Command line](#command-line)
- [Troubleshooting](#troubleshooting)
- [Scope of this version](#scope-of-this-version)
- [Examples](#examples)
- [Credits, license and disclaimer](#credits-license-and-disclaimer)

## Requirements

**To build seeds:**
- Windows 10/11 or Windows Server 2016 or later.
- Windows PowerShell 5.1 (built into Windows). Nothing to install.

**To deploy:**
- VMware vSphere/ESXi.
- The stock Veeam **13.2+** ISO for the appliance: the **Veeam Infrastructure Appliance** ISO
  for proxies and hardened repositories, the **Veeam Software Appliance** ISO for backup servers
  and Enterprise Manager.
- One free static IPv4 address per appliance, and a DNS A record for each.
- VMs sized per Veeam's system requirements for that appliance, with one network adapter each.

## Download and verify

Download the kit zip only from this project's GitHub **Releases** page. Each release ships a
`.zip.sha256` checksum next to the zip. Check it before you run anything:

```powershell
(Get-FileHash .\Veeam-Appliance-Seed-Builder-<version>.zip -Algorithm SHA256).Hash
```

Compare the result with the value in the `.sha256` file.

The checksum proves the file is intact. To also prove where it came from (built by this
project's GitHub Actions release workflow, not swapped), each release carries a signed
build-provenance attestation. Verify it with the GitHub CLI ([`gh`](https://cli.github.com/)):

```powershell
gh attestation verify .\Veeam-Appliance-Seed-Builder-<version>.zip --repo bbark-veeam/Appliance-Seed-Builder
```

Then right-click the zip, **Properties**, tick **Unblock**, and extract it to a local folder
(not a network share).

The kit contains:

| File | Purpose |
|---|---|
| `Launch-SeedBuilder.cmd` | Double-click to start the Seed Builder. |
| `SeedBuilder.ps1` | The Seed Builder window. |
| `Appliance.Seed\` | The PowerShell module that validates and builds everything. |
| `README.md`, `WHATS-NEW.md`, `LICENSE`, `DISCLAIMER.md` | This guide, the release notes, the MIT license and the disclaimer. |
| `VERSION`, `CREDITS.md` | Version and thanks. |

## Quick start

1. Double-click **`Launch-SeedBuilder.cmd`**.
2. **Profile name:** a short name for this batch, for example `site1-proxies`. It names the run
   folder.
3. **Appliance:** pick the appliance and, for a VIA, the disk layout. One run builds one kind
   of appliance; make a separate run for each kind.
4. **Network:** prefix length, default gateway, DNS servers and DNS suffix, shared by every
   appliance in the batch. Choose how MAC addresses are set (see
   [MAC addresses](#mac-addresses)).
5. **Time:** NTP servers (blank = the appliance default).
6. **Accounts:** the `veeamadmin` password, and the `veeamso` password if the Security Officer
   is enabled. The messages under each box show what the password policy still needs.
7. **Appliances:** one row per VM. Type the rows, **Import CSV**, or paste from Excel.
8. **Validate.** Rows with a problem show **fix**; hover over the cell for the reason. Good
   rows show the **MAC to set** on that VM.
9. **Build seed ISOs.** Check the appliance named in the confirmation: the seed decides what each
   VM installs. When it finishes, **Open run folder** shows one `<host>-seed.iso` per
   appliance and **Open report** opens `run-report.txt` with the next steps.

**Save profile** stores the settings (never the passwords) so you can reload them for the next
batch. **Export CSV** saves the appliance list.

## Deploy the appliances

For each appliance:

1. **Create the DNS A record** for its FQDN (`<hostname>.<DNS suffix>`). The run writes
   `dns-records.csv` and `New-DnsRecords.ps1`, which creates them on a Windows DNS server
   (dry run unless you add `-Apply`). Without the record, first boot stalls for about 5-6
   minutes.
2. **Set the VM's MAC address**, with the VM powered off, to the MAC in the report:
   - *Recommended MAC* mode: set the network adapter's MAC to **Manual** with the MAC to set.
     The report includes a PowerCLI line per VM if you prefer to script it in your own session.
   - *MAC column* mode: nothing to change; check the MAC in the report is the VM's.
3. **Attach two CD drives:** the stock ISO on CD drive 1 (boot from it) and the appliance's
   `<host>-seed.iso` on CD drive 2. Use the VIA ISO for proxies and hardened repositories, the
   VSA ISO for backup servers and Enterprise Manager; the report names the right one.
4. **Power on.** The installer skips its boot menu and runs unattended; first boot then
   applies the settings. The console info screen shows the role, hostname and IP when done.
5. **Sign in** to check the accounts (see [Accounts](#accounts)). `veeamso` signs in through
   the Host Management web UI.
6. **Detach the seed ISO and delete it from the datastore.**

When every appliance is deployed, delete the run folder too (keep `secrets.json` only if you
will build matching seeds again; see [Security](#security)).

## Settings reference

### Appliance

| Setting | Values |
|---|---|
| Appliance | VIA: **Proxy**; **Proxy with iSCSI** (storage proxy, prepared for direct storage access); **Hardened Repository**. VSA: **Backup & Replication server**; **Enterprise Manager** |
| Disks | **Separate OS and data disks**, or **Single disk** (one disk holds everything). VSA appliances always use separate disks. |

### Network

Shared by every appliance in the batch; a row in the appliance list can override the gateway
and DNS servers, and its IP can carry its own `/prefix`.

| Setting | Notes |
|---|---|
| Prefix length | 8-30 |
| Default gateway | Must be inside each appliance's subnet. Blank = set per row. |
| DNS servers | One or more IPv4 addresses. The first one is used by **Check DNS A records first**. |
| DNS suffix | Forms each appliance's FQDN for the DNS check and the DNS record list. |

### MAC addresses

The seed matches the appliance's network adapter by MAC address, so the VM's MAC and the seed
must agree. Two ways to get there:

- **Recommended MAC from each IP** (default). Each appliance gets `00:50:56` followed by the
  low 22 bits of its IP address (for example `10.0.0.75` gets `00:50:56:00:00:4b`). That falls in
  the range ESXi accepts as a manual MAC (`00:50:56:00:00:00` to `00:50:56:3F:FF:FF`). You set it
  on the VM before first power-on. A MAC typed in a row overrides it for that appliance.
  - Duplicates inside a batch are refused. To check against VMs that already exist, export
    their MACs and choose the file under **MACs already in use**, for example from your own
    PowerCLI session:
    ```powershell
    Get-VM | Get-NetworkAdapter | Select-Object Parent, Name, MacAddress | Export-Csv existing-macs.csv
    ```
- **Use the MAC column.** Create the VMs first, copy each VM's MAC from the hypervisor into
  its row, then build the seeds.

### Time

NTP servers are IP addresses or DNS names. **Sync time at first boot** makes the appliance
sync once during first boot; leave it off if the NTP servers are not reachable yet.

### Accounts

**Password policy** (the appliance's own): 15+ characters, with an uppercase letter, a
lowercase letter, a digit and a special character; no more than 4 characters of the same
type in a row and no more than 3 identical characters in a row. The `veeamadmin` and `veeamso`
passwords must differ.

| Setting | At first sign-in |
|---|---|
| veeamadmin, permanent, MFA off | Signs in with no prompts. |
| veeamadmin, permanent, MFA on | Asks for a code from the MFA key in the run's `secrets.json`. |
| veeamadmin, temporary | Forces a password change (MFA setup first if MFA is on). |
| veeamso, permanent | Asks for a code from the MFA key in `secrets.json`; no setup. |
| veeamso, temporary | MFA setup, then a forced password change. |
| veeamso disabled | No `veeamso` account is created. |

- MFA is always on for `veeamso`.
- A **Hardened Repository without a Security Officer** requires `veeamadmin` MFA; the tool
  turns it on and locks it.
- Every seed in a run shares one set of MFA keys and one recovery token, so you add each MFA
  key to your authenticator once per run. **Reuse MFA keys and recovery token** takes the
  `secrets.json` of an earlier run, so a later batch matches the earlier one. The tool refuses
  a file that does not fit the current account settings.

### Appliance list columns

The same columns are used by the grid, **Import CSV** and **Export CSV**.

| Column | Required | Notes |
|---|---|---|
| `vm_name` | no | The VM's name in the hypervisor. Blank = the hostname. Used in the report and the PowerCLI lines. |
| `hostname` | yes | Letters, digits and hyphens, 1-63 characters, not starting or ending with a hyphen. |
| `ip` | yes | IPv4 address, optionally with `/prefix`. |
| `gateway` | no | Overrides the default gateway for this row. |
| `dns` | no | Overrides the DNS servers for this row; separate several with `;`. |
| `mac` | MAC-column mode | The VM's MAC; in recommended-MAC mode, an optional override. |

Pasting from Excel works with or without a header row. With a header, columns are matched by
name (`hostname`, `ip`, `vm_name`, ...); without one, values fill the columns from the
selected cell.

## What a run produces

Each build creates a new folder, readable only by your account, under
`Documents\Veeam Appliance Seed Builder\Seeds\` (or the output folder you choose):

```
<yyyyMMdd-HHmmss>-<profile name>\
  run-report.txt        what was built and the next steps (no passwords, hashes or keys)
  secrets.json          the run's MFA keys and recovery token (only if the settings need them)
  hosts.csv             every appliance with its IP, MAC and seed ISO
  dns-records.csv       the DNS A records to create
  New-DnsRecords.ps1    creates them on a Windows DNS server (dry run unless -Apply)
  seeds\<host>\         the seed files: user-data, meta-data, network-config, and the
                        install file for the appliance: veeam-proxy-autoinstall.json (VIA),
                        veeam-vbr-autoinstall.json (backup server) or
                        veeam-em-autoinstall.json (Enterprise Manager)
  iso\<host>-seed.iso   the seed ISO to attach (volume label cidata)
```

Nothing is written until every check passes, and a run that fails part-way removes its own
folder. A complete example is in [`examples/run/`](examples/run/).

## Security

- **Passwords** are checked against the appliance policy and written only as sha512-crypt
  hashes with a fresh salt per seed. They are never saved: not in profiles, not in the run
  folder, not in logs. The window clears them after a successful build.
- **Seeds and `secrets.json` are sensitive.** They hold the MFA keys and the recovery token.
  The run folder is restricted to your account; keep it that way. Delete every seed ISO from the
  datastores once its appliance is deployed, and delete the run folder when the batch is done.
  Keep `secrets.json` only if you will build matching seeds later, somewhere access-controlled.
- **After first boot, the appliance no longer reads the seed.** A seed left attached does not
  re-apply, but delete it anyway.
- **Local only.** The tool makes no network connections except the optional DNS lookups of
  **Check DNS A records first**, against the first DNS server in your settings.
- **Output location.** The tool refuses output folders under Windows system folders, a drive
  root, or the kit folder.

## Command line

The window is a front end for the `Appliance.Seed` PowerShell module, which you can also
script directly from Windows PowerShell 5.1 or PowerShell 7:

```powershell
Import-Module .\Appliance.Seed\Appliance.Seed.psd1

# Build from a saved profile and an appliance list (prompts for the passwords).
New-ApplianceSeeds -ProfilePath .\site1-proxies.json -ManifestPath .\site1-proxies-hosts.csv -CheckDns

# Reuse the MFA keys of an earlier run, and check against MACs already in use.
New-ApplianceSeeds -ProfilePath .\site1-proxies.json -ManifestPath .\batch2.csv `
    -SecretsPath .\earlier-run\secrets.json -ExistingMacsPath .\existing-macs.csv
```

| Command | Does |
|---|---|
| `New-ApplianceSeeds` | Validates everything, then builds the run folder and seed ISOs. |
| `Test-ApplianceSeedRun` | Runs every check without building, and returns the MAC each seed will use. |
| `Import-ApplianceProfile` / `Export-ApplianceProfile` | Reads / validates and writes a profile file. |
| `New-ApplianceProfileDocument`, `ConvertTo-ApplianceProfile` | Builds / validates a profile in memory. |
| `Import-ApplianceManifest` / `Export-ApplianceManifest`, `ConvertTo-ApplianceManifest` | Appliance lists from and to CSV, or from rows in memory. |
| `Import-ApplianceExistingMacs` | Reads a list of MACs already in use. |
| `Test-ApplianceFleet` | Validates an appliance list against a profile. |
| `Test-AppliancePassword` | Lists what a password still needs for the appliance policy. |
| `ConvertTo-AppliancePasswordHash` | A sha512-crypt hash with a fresh salt. |
| `New-ApplianceSeedIso` | Packs one seed folder into a verified seed ISO. |

`Get-Help <command> -Full` describes each one. The profile format is shown in
[`examples/profiles/`](examples/profiles/).

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| The boot menu appears | The installer did not find the seed. Check the seed ISO is attached and connected as a second CD drive, with the stock ISO on CD drive 1 as the boot device. |
| First boot pauses for about 5-6 minutes | The appliance's DNS A record is missing. Create it; the build's DNS check flags this. |
| The appliance comes up with no IPv4 address and **Network** lists no adapter | The VM's MAC does not match the seed. Fix it in the appliance console: sign in, Esc, **Advanced network**, select the `cloud-init nic0` connection, **Delete**, quit. **Network** then lists the adapter and you can set the IP. Or redeploy with the MAC corrected. |
| **Advanced network** shows `cloud-init ens34` next to `ens34` | Normal. `cloud-init <adapter>` holds the static IP; do not delete it. Only a profile named `cloud-init nic0` is a leftover from a wrong MAC. |
| A fixed seed has no effect | After first boot the appliance never reads a seed again. Redeploy the appliance. |
| **Build seed ISOs** stays grey | A password is missing, fails the policy, does not match its confirmation, or veeamso's equals veeamadmin's. The message under each password says which. |
| A row shows **fix** | Hover over its **Check** cell for every problem in that row. |
| `Launch-SeedBuilder.cmd` closes with an error | Run it from a PowerShell window to see the message: `powershell -NoProfile -ExecutionPolicy Bypass -STA -File .\SeedBuilder.ps1` |

## Scope of this version

- Veeam Infrastructure Appliance 13.2 or later: Proxy, Proxy with iSCSI, Hardened Repository.
- Veeam Software Appliance 13.2 or later: Backup & Replication server, Enterprise Manager,
  installed from the ISO. The seed sets the same things as for a VIA (hostname, network, NTP,
  accounts). Domain join, high availability and the license are set up afterwards in the
  appliance as usual.
- Tested on VMware vSphere/ESXi.
- One network adapter per appliance, static IPv4.
- Seeds are built on Windows.

## Examples

The [`examples/`](examples/) folder in this repository (not part of the download) shows every
file the tool reads and writes: profiles for each role, appliance lists, an existing-MACs file,
a complete run folder with seed ISOs, and the answer file inside each seed. All of it is
throwaway example data; see its README.

## Credits, license and disclaimer

- Thanks to everyone who has tested and improved the Seed Builder: [CREDITS.md](CREDITS.md).
- [MIT License](LICENSE).
- [Disclaimer](DISCLAIMER.md): not a Veeam product, provided as-is without support.
