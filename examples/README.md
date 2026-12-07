# Examples

> **Example data only. Never deploy anything from this folder.** These files are in the
> repository to show what the Seed Builder reads and writes. They are **not** part of the
> download package.

Every password hash in these examples comes from a random password that was generated for the
example run and thrown away. Nobody knows those passwords, so the example seeds cannot be used
to sign in to anything. The MFA keys and recovery token in `secrets.json` are just as
throwaway. All names, IP addresses and MACs are made up.

## What's here

| Folder | What it shows |
|---|---|
| [`profiles/`](profiles/) | The settings files that **Save profile** writes and **Load profile** reads: one per role. No passwords. |
| [`host-lists/`](host-lists/) | Appliance lists in the CSV format of **Import CSV** / **Export CSV**, and an existing-MACs file. |
| [`run/`](run/) | A complete run folder, as **Build seed ISOs** creates it, for `profiles/hardened-repo.profile.json` + `host-lists/site1-repos.csv`. |
| [`answer-files/`](answer-files/) | The appliance answer file from each example seed (`/opt/veeam/hostmanager/veeamhostmanager-init.cfg`), extracted from `user-data` so it is easy to read. |

### Profiles

| File | Role | Disks | MACs | veeamadmin | veeamso |
|---|---|---|---|---|---|
| `proxy.profile.json` | Proxy | single | recommended from each IP | temporary, MFA on | temporary |
| `storage-proxy.profile.json` | Proxy with iSCSI | separate | MAC column | permanent, MFA on | disabled |
| `hardened-repo.profile.json` | Hardened Repository | separate | recommended from each IP | permanent, MFA on | permanent |
| `backup-server.profile.json` | Backup & Replication server (VSA) | separate (always) | recommended from each IP | permanent, MFA on | permanent |
| `enterprise-manager.profile.json` | Enterprise Manager (VSA) | separate (always) | recommended from each IP | temporary, MFA on | temporary |

VSA profiles (`"product": "vbr"` or `"em"`) have no `role`, `iscsi` or `singleDisk`.

### Host lists

| File | Use with | Shows |
|---|---|---|
| `site1-repos.csv` | `hardened-repo.profile.json` | the minimum: VM name, hostname, IP (one with an explicit `/24`) |
| `site1-proxies.csv` | `proxy.profile.json` | a row with its own gateway, DNS server and a MAC override |
| `site2-storage-proxies.csv` | `storage-proxy.profile.json` | MAC-column mode: every row carries the VM's MAC from the hypervisor |
| `site1-backup-server.csv` | `backup-server.profile.json` | a single backup server |
| `hq-enterprise-manager.csv` | `enterprise-manager.profile.json` | a single Enterprise Manager server |
| `existing-macs.csv` | **MACs already in use** | a PowerCLI export (`Parent`, `Name`, `MacAddress`) checked for duplicates |

### The run folder

```
20261204-201852-site1-repos\
  run-report.txt        what was built and the next steps (no passwords, hashes or keys)
  secrets.json          the MFA keys and recovery token shared by the run's seeds
  hosts.csv             every appliance with its IP, MAC and seed ISO
  dns-records.csv       the A records to create
  New-DnsRecords.ps1    creates them (dry run unless -Apply)
  seeds\<host>\         user-data, meta-data, network-config, veeam-proxy-autoinstall.json
                        (a VSA run has veeam-vbr- or veeam-em-autoinstall.json instead)
  iso\<host>-seed.iso   the seed folder as an ISO (volume label cidata)
```

The paths in `run-report.txt` show where a Windows run would put things. The example ISOs were
packed with the same layout the tool writes (ISO 9660 + Joliet, label `cidata`); the tool's own
ISO check passes for each.
