<div align="center">
  <h1><img alt="SENGOAD cyber-samurai logo" width="720" src="./docs/mkdocs/docs/img/logo_SENGOAD.png"></h1>
  <br>
</div>

**SENGOAD** — a Sengoku-jidai reskin of GOAD (v3)

:bookmark: Documentation : [https://orange-cyberdefense.github.io/GOAD/](https://orange-cyberdefense.github.io/GOAD/)

## 🏯 SENGOAD — Sengoku Jidai reskin

SENGOAD re-skins the lab's *Game of Thrones* names to the Japanese **Sengoku Jidai** (Warring States) period — famous clans and warlords (Oda, Toyotomi, Takeda, Mōri, …) with **kanji display names**. See the full name correspondence:

- 🗾 [GOAD → SENGOAD mapping (English)](./docs/SENGOAD_mapping_EN.md)
- 🇯🇵 [GOAD → SENGOAD 対応表（日本語）](./docs/SENGOAD_mapping_JA.md)

**Reskinning a lab?** Run the offline preflight to catch broken references, `domain_name`/folder mismatches, host/inventory drift and bad YAML *before* standing up any VMs (stdlib-only, exits non-zero on failure — handy for CI):

```bash
python3 scripts/preflight.py            # all labs + extensions
python3 scripts/preflight.py SENGOAD    # one lab
```

## Description
SENGOAD is a Sengoku-jidai reskin of GOAD — a pentest Active Directory lab.
The purpose of this lab is to give pentesters a vulnerable Active directory environment ready to use to practice usual attack techniques.

> [!CAUTION]
> This lab is extremely vulnerable, do not reuse recipe to build your environment and do not deploy this environment on internet without isolation (this is a recommendation, use it as your own risk).<br>
> This repository was build for pentest practice.

## Windows audit logging

The five base SENGOAD hosts use [WELA 3.1.1](https://github.com/Yamato-Security/WELA/releases/tag/v3.1.1).
Provisioning applies the Yamato Security baseline and targeted file and registry auditing
with `configure-sacl`. The default targets cover machine settings and user profiles.
Optional high-volume targets stay off. On SHIRAKAWA, `configure-iis -Control AuditPolicy,Sacl`
also audits existing ASP.NET registry keys and WinSxS targets without changing IIS request logging.

The optional AZUCHI workstation (`ws01`) keeps its default Windows logging.
The WELA and Sysmon playbooks skip it even when the extension inventory is loaded.

To check coverage, open an elevated 64-bit PowerShell session on a base host.

```powershell
Set-Location C:\Tools\WELA\3.1.1
.\WELA.ps1 audit-settings -Baseline YamatoSecurity
.\WELA.ps1 audit-sacl
# On SHIRAKAWA
.\WELA.ps1 audit-iis
```

If an ASP.NET application first creates its keys after provisioning, rerun
`.\WELA.ps1 configure-iis -Control AuditPolicy,Sacl -Auto` while its application pool is active.

## Licenses
This lab use free Windows VM only (180 days). After that delay enter a license on each server or rebuild all the lab (may be it's time for an update ;))

## Available labs

- SENGOAD Lab family and extensions overview
<div align="center">
<img alt="SENGOAD lab family and extensions overview" width="800" src="./docs/img/diagram-GOADv3-full.png">
</div>

- [SENGOAD](https://orange-cyberdefense.github.io/GOAD/labs/GOAD/) : 5 vms, 2 forests, 3 domains (full SENGOAD lab)
<div align="center">
<img alt="SENGOAD full lab (5 VMs)" width="800" src="./docs/img/diagram-SENGOAD-full.png">
</div>

- [SENGOAD-Light](https://orange-cyberdefense.github.io/GOAD/labs/GOAD-Light/) : 3 vms, 1 forest, 2 domains (smaller SENGOAD lab for those with a smaller pc)
<div align="center">
<img alt="GOAD Light" width="600" src="./docs/img/GOAD-Light_schema.png">
</div>

- [MINILAB](https://orange-cyberdefense.github.io/GOAD/labs/MINILAB/): 2 vms, 1 forest, 1 domain (basic lab with one DC (windows server 2019) and one Workstation (windows 10))

- [SCCM](https://orange-cyberdefense.github.io/GOAD/labs/SCCM/) : 4 vms, 1 forest, 1 domain, with microsoft configuration manager installed
<div align="center">
<img alt="SCCM" width="600" src="./docs/img/SCCMLAB_overview.png">
</div>

- [NHA](https://orange-cyberdefense.github.io/GOAD/labs/NHA/) : A challenge with 5 vms and 2 domains. no schema provided, you will have to find out how break it.
<div align="center">
<img alt="SCCM" width="600" src="./docs/img/logo_NHA.jpeg">
</div>

- [DRACARYS](https://orange-cyberdefense.github.io/GOAD/labs/DRACARYS/) : A challenge with 3 vms and 1 domains. no schema provided, you will have to find out how break it.
<div align="center">
<img alt="SCCM" width="600" src="./docs/img/dracarys_logo.png">
</div>
