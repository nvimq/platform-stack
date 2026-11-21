# Runbook: Hyper-V host high CPU / VM CPU contention

**Alerts:** `HyperVHostHighCpu` (logical processors > 85% for 15m), `HyperVVmCpuContention`
(vCPU wait per dispatch > 1 ms), `WindowsHighCpu`.

## Key concept
On a Hyper-V host the Windows "Processor % Time" counter (and Task Manager) shows only the
**root partition** - the management OS - not the guests. A host can look idle while VMs
saturate every core. The real host load is
`Hyper-V Hypervisor Logical Processor\% Total Run Time`, exported by windows_exporter as
`windows_hyperv_hypervisor_logical_processor_total_run_time_seconds_total`.
CPU **wait time per dispatch** is the contention signal: a vCPU is ready to run but no
physical core is free. That is what users feel as slowness, even at 70% average load.

## Triage
1. Grafana → *Windows host* → Hyper-V row: host load, CPU per VM, wait per dispatch.
2. Who is burning CPU:
   ```powershell
   Get-HyperVInventory -ComputerName hv-01 | Sort-Object CpuUsagePercent -Descending |
     Select-Object -First 10 Name, State, ProcessorCount, CpuUsagePercent, MemoryAssignedMB
   Get-Counter '\Hyper-V Hypervisor Virtual Processor(*)\% Guest Run Time' -ComputerName hv-01 |
     Select-Object -ExpandProperty CounterSamples | Sort-Object CookedValue -Descending | Select-Object -First 10 InstanceName, CookedValue
   ```
3. Oversubscription: total vCPUs vs logical processors.
   ```powershell
   $vcpu = (Get-VM -ComputerName hv-01 | Where-Object State -eq Running | Measure-Object ProcessorCount -Sum).Sum
   $lp   = (Get-CimInstance Win32_ComputerSystem -ComputerName hv-01).NumberOfLogicalProcessors
   "{0} vCPU on {1} LP = {2:N1}:1" -f $vcpu, $lp, ($vcpu / $lp)
   ```
   Up to ~4:1 is usually fine for mixed workloads; latency-sensitive SQL wants close to 1:1.
4. Root partition itself busy (backup agent, antivirus scanning VHDX files, Windows Update)?
   Check `\Hyper-V Hypervisor Root Virtual Processor(*)\% Total Run Time`. Exclude VHDX/VM
   folders from antivirus real-time scanning.

## Mitigation
- One runaway VM: work with its owner; cap it with `Set-VMProcessor -VMName X -Maximum 50`
  (percent of its vCPUs) or lower `-RelativeWeight` for batch VMs.
- Host saturated: live-migrate VMs (`Move-VM` / Failover Cluster Manager) to a less loaded node;
  if the cluster is saturated overall, it is a capacity request.
- Too many vCPUs on big VMs increases scheduling wait - right-size (4 busy vCPUs beat 16 idle ones).

## Proxmox / VMware equivalents
Proxmox: `pressure_cpu` / `%steal` inside guests. VMware: CPU Ready (%RDY in esxtop) - the same
concept as Hyper-V CPU wait time per dispatch.
