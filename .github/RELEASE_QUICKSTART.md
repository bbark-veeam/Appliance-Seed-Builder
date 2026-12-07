## Quick start

> **Not a Veeam product**: independent courtesy tooling, provided as-is, with no warranty or Veeam support. See `DISCLAIMER.md` and `LICENSE`.

Builds one **seed ISO** per appliance so Veeam **13.2+** appliances (VIA proxies and hardened repositories, VSA backup servers and Enterprise Manager) deploy unattended from the **stock Veeam ISO**, each with its own hostname, static IP, accounts and NTP.

**You need:** Windows 10/11 or Server 2016+ (Windows PowerShell 5.1 is built in), VMware vSphere/ESXi, and the stock VIA or VSA 13.2+ ISO.

1. Check the download: `(Get-FileHash .\<zip> -Algorithm SHA256).Hash` must match the `.sha256` file.
2. Right-click the zip, **Properties**, **Unblock**, then extract it to a local folder.
3. Double-click **`Launch-SeedBuilder.cmd`**, fill in the settings and the appliance list, **Validate**, **Build seed ISOs**.
4. Per VM: create its DNS A record, set its MAC from the report, attach the stock ISO (CD 1) and its seed ISO (CD 2), power on.
5. Delete the seed ISOs and the run folder once the appliances are deployed.

Full detail in `README.md`.
