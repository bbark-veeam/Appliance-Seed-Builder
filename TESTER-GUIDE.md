# Veeam Appliance Seed Builder: tester guide

Pre-release **v1.0.0**. Thank you for testing. This guide takes about 30 minutes for the
GUI checks (no hypervisor needed), plus about 30 minutes per appliance if you also deploy one.

> Community tool, **not an official Veeam product**. Use a lab, not production.

## What it does

The Seed Builder makes one small **seed ISO** per appliance. Boot a VM from the **stock Veeam
13.2 ISO** (Veeam Infrastructure Appliance or Veeam Software Appliance) with its seed ISO in a
second CD drive, and the appliance installs and configures itself with no prompts:

- the appliance (VIA: Proxy, Proxy with iSCSI, Hardened Repository; VSA: Backup & Replication
  server, Enterprise Manager) and, for a VIA, the disk layout
- hostname, static IPv4 address, gateway, DNS
- NTP
- the `veeamadmin` and `veeamso` accounts

Passwords are never stored. They go into the seeds only as salted hashes.

**Supported in this version:** Veeam Infrastructure Appliance and Veeam Software Appliance 13.2 or later, VMware vSphere/ESXi,
one network adapter per appliance, static IPv4.

## What you need

- Windows 10/11 or Windows Server 2016 or later, with Windows PowerShell 5.1 (built in).
  Nothing to install. (If you can, also try it from a non-admin account and tell us how it went.)
- For Part 2 only: an ESXi/vSphere lab, the stock VIA or VSA 13.2 ISO, a free IP address, and the
  ability to create a DNS A record.

## Setup

1. If you received a zip: right-click it, **Properties**, tick **Unblock**, **OK**. Then extract
   it to a local folder (not a network share), for example `C:\Tools\SeedBuilder`.
2. Double-click **`Launch-SeedBuilder.cmd`**.

Your settings and output go under `Documents\Veeam Appliance Seed Builder\`.

## Part 1: the GUI (no hypervisor needed)

Note what you expected wherever the result is different.

| # | Do this | Expected |
|---|---|---|
| 1 | Launch the tool. | The window fits your screen; nothing is cut off or overlapping. |
| 2 | Fill in **Network**: gateway, one or two DNS servers, DNS suffix. Leave the prefix at 24. | Accepted as typed. |
| 3 | Type two rows in **Appliances** (hostname and IP; leave VM name blank). Add a third row with hostname `bad_name`. Click **Validate**. | The bad row shows **fix** in Check; hovering over it gives the reason. The good rows show a **MAC to set** starting `00:50:56`. |
| 4 | Copy a few rows from Excel (or any spreadsheet) and paste them: once with the whole grid selected, once while typing in a cell. Try with and without a header row (`hostname`, `ip`, `vm_name`, ...). | Every value lands in its own column. |
| 5 | Type a veeamadmin password. Try a short one, then a valid one, then a mismatched confirm. | The message under it updates as you type and lists what is missing. |
| 6 | Give veeamso the same password as veeamadmin. | "must differ" and **Build** stays grey. |
| 7 | Set **Appliance** to Hardened Repository and untick **Security Officer**. | veeamadmin **MFA** ticks itself and locks. |
| 7a | Set **Appliance** to Backup & Replication server, then Enterprise Manager. | **Disks** switches to separate disks and locks. Back on Proxy it unlocks. |
| 8 | Back to Proxy, fix the passwords, remove the bad row, **Build seed ISOs**. | Progress in the status line, then a summary. **Open run folder** shows `iso\<host>-seed.iso` per row. **Open report** opens `run-report.txt`. |
| 9 | **Save profile**, change some settings, **Load profile**. | The saved settings come back. Passwords are not saved. |
| 10 | **Export CSV**, **Clear**, **Import CSV**. | The same rows come back. |

### Password policy (from the appliance)

15+ characters, with an uppercase letter, a lowercase letter, a digit and a special
character; no more than 4 characters of the same type in a row and no more than 3 identical
characters in a row. veeamadmin and veeamso passwords must differ.

## Part 2: deploy one appliance (optional, needs a lab)

1. In the Seed Builder, build a seed for one appliance (Part 1, step 8). Note its **MAC to set**.
2. Create the DNS A record for the appliance's FQDN. A missing record stalls first boot for
   about 5-6 minutes.
3. Create the VM following Veeam's requirements for that appliance. For a VIA, choose
   **Single disk** in the tool only if the VM has one disk; a VSA always needs separate OS and
   data disks.
4. **Before the first power-on**, set the VM's network adapter MAC to **Manual** with the
   MAC to set from the report. `run-report.txt` also has a PowerCLI line for it.
5. Upload the stock ISO (VIA for proxies and repositories, VSA for a backup server or
   Enterprise Manager) and `<host>-seed.iso` to a datastore. Attach the stock ISO to CD
   drive 1 (boot from it) and the seed ISO to CD drive 2. Power on.

**Expected:**

- No boot menu; the install runs by itself.
- The console info screen shows the role, the hostname and the static IP.
- Sign-in behaviour depends on the account settings you chose:

  | Account setting | First sign-in |
  |---|---|
  | veeamadmin, permanent, MFA off | Signs in, no prompts |
  | veeamadmin, permanent, MFA on | Asks for a code from the key in the run's `secrets.json` |
  | veeamadmin, temporary | Forces a password change (MFA setup first if MFA is on) |
  | veeamso, permanent | Code from the key in `secrets.json`, no setup |
  | veeamso, temporary | MFA setup, then a forced password change |
  | veeamso unticked | No veeamso account exists |

  veeamso signs in through the Host Management **web UI**, not the console.
- In **Advanced network** you will see a profile named `cloud-init <adapter>` (for example
  `cloud-init ens34`) next to `ens34`. That is normal: it holds the static IP. Do not delete it.

**Afterwards:** detach the seed ISO and **delete it from the datastore**, and delete the run
folder. The seeds hold the MFA keys and recovery token.

## Part 3: try to break it

Anything goes. Some ideas:

- Duplicate hostnames, IPs or MACs; an IP that is the network or broadcast address; a gateway
  in a different subnet; a prefix outside 8-30; a very long DNS suffix.
- **Use the MAC column** mode with a missing or malformed MAC.
- A **MACs already in use** file that contains one of the recommended MACs.
- Reuse a `secrets.json` from a run with different account settings (it should be refused).
- An output folder under `C:\Program Files` or the drive root (it should be refused).
- A large list (50+ rows): how long does the build take?
- Close the window while a build is running.
- **Check DNS A records first** with records missing, or pointing at the wrong IP.

## What to send back

- The version from the title bar, your Windows version, and `$PSVersionTable.PSVersion`.
- For each problem: what you did, what you expected, what happened, and a screenshot.
- `run-report.txt` from a run, if relevant. It holds no passwords, hashes or keys.

**Never send** `secrets.json`, seed ISOs, the `seeds\` folder or any password. If something
needs them to explain, describe it instead.

## Credits

We'd like to thank you in [CREDITS.md](CREDITS.md). When you send your results, tell us how you
would like to be listed: your name, a GitHub handle, or not at all. Nobody is listed without
saying yes.
