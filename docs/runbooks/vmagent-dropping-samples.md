# Runbook: vmagent dropping samples

**Alerts:** `VMAgentDroppingSamples` (page), `VMAgentRemoteWriteQueueGrowing` (warning).

## Why it pages
Dropped samples are permanent gaps in metrics. Gaps break SLO maths (error ratio over a
window with missing data), hide incidents, and make capacity graphs lie. vmagent buffers
remote-write data on disk (`remoteWriteSettings.maxDiskUsagePerURL`); drops start only when
that buffer is full or data is rejected.

## Triage
```bash
VM="kubectl get --raw /api/v1/namespaces/monitoring/services/vmagent-vmks:8429/proxy"
$VM/metrics | grep -E 'vmagent_remotewrite_(packets_dropped|requests_total|retries)|vm_persistentqueue_bytes_(pending|dropped)'
kubectl -n monitoring logs deploy/vmagent-vmks -c vmagent --since=15m | grep -iE 'error|cannot|dropping' | tail
```
Questions:
1. **Is vminsert reachable and healthy?** `kubectl -n monitoring get pods -l app.kubernetes.io/name=vminsert`;
   errors like `connection refused` / 5xx mean the remote side is down → fix vminsert/vmstorage first.
2. **Is vmstorage rejecting data?** Low disk (`vm_free_disk_space_bytes`), read-only mode, or
   `vm_too_long_rows_total` / label limits. Check vmstorage logs.
3. **Cardinality explosion?** A new deployment adding a `user_id`/`request_id` label:
   `$VM/api/v1/status/tsdb` on vmselect, or `topk(10, count by (__name__)({__name__=~".+"}))`.
4. **vmagent itself under-sized?** CPU throttling / OOMKilled in `kubectl describe pod`.

## Mitigation
| Cause | Action |
|---|---|
| remote storage down | restore vminsert/vmstorage; vmagent replays its disk queue automatically |
| disk queue full | temporarily raise `maxDiskUsagePerURL` (needs PVC space), then fix the backend |
| cardinality | drop the label with `metricRelabelConfigs` on the offending VMServiceScrape; ask the team to fix instrumentation |
| vmagent CPU-bound | raise limits or shard: `vmagent.spec.shardCount` |

## Afterwards
Annotate the gap on dashboards (Grafana annotation) so nobody mis-reads it later; if SLO data
was affected, note it in the SLO report.
