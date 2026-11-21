# Runbook: disk almost full

**Alerts:** `NodeFilesystemAlmostFull` (warning, <10% free), `NodeFilesystemCriticallyFull` (page, <5%),
`NodeFilesystemFillingUp` (warning, full within 24h at current rate), `WindowsDiskAlmostFull`.

## Impact
A full root/var disk stops logging, breaks package installs, makes kubelet evict pods
(`DiskPressure`), corrupts databases that cannot write WAL, and on Windows stops IIS
from writing logs (requests still served, but auditing is lost) or the pagefile from growing.

## Triage (5 minutes)
1. Which host and mount? The alert labels carry `instance` and `mountpoint` / `volume`.
2. Is it growing or static? Grafana → *Platform overview* → "Lowest free disk per host",
   or `predict_linear(node_filesystem_avail_bytes{instance="X"}[6h], 24*3600)`.
3. Find the biggest consumers.

Linux:
```bash
sudo du -xh --max-depth=2 /var | sort -h | tail -20
sudo journalctl --disk-usage
sudo find / -xdev -type f -size +500M -printf '%s %p\n' 2>/dev/null | sort -n | tail
# deleted-but-open files (space not freed until the process restarts)
sudo lsof +L1 | sort -k7 -n | tail
```
Kubernetes node:
```bash
sudo crictl images | sort -k4 -h | tail      # image bloat
sudo du -sh /var/lib/containerd /var/log/pods
```
Windows:
```powershell
Get-HostHealth | Select-Object -ExpandProperty Disks            # PlatformOps
Get-ChildItem C:\ -Recurse -File -ErrorAction SilentlyContinue |
  Sort-Object Length -Descending | Select-Object -First 20 FullName, @{n='GB';e={[math]::Round($_.Length/1GB,2)}}
```

## Mitigation
| Cause | Safe action |
|---|---|
| journald | `sudo journalctl --vacuum-size=500M`; set `SystemMaxUse=` in journald.conf |
| app logs without rotation | add logrotate; truncate (don't `rm`) the open file: `: > file.log` |
| deleted-but-open files | restart the owning process (`lsof +L1` shows it) |
| container images | `sudo crictl rmi --prune` (kubelet GC thresholds may be too loose) |
| IIS logs | `Invoke-IISLogRotation -CompressAfterDays 3 -DeleteAfterDays 30` (PlatformOps), schedule it |
| Windows component store | `Dism /Online /Cleanup-Image /StartComponentCleanup` |
| Hyper-V checkpoints (`.avhdx`) | `Get-HyperVInventory | ? CheckpointCount -gt 0` then merge/remove old checkpoints |
| PostgreSQL WAL | check replication slots: `select slot_name, active from pg_replication_slots;` an inactive slot retains WAL forever |

Then extend the volume if growth is legitimate (LVM `lvextend -r`, cloud volume resize, VHDX `Resize-VHD`).

## Follow-up
- Root cause in the ticket: which process, why no rotation/retention.
- If `NodeFilesystemFillingUp` fired first and nobody acted, review routing for warnings.
