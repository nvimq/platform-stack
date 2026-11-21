# Runbook: OpenSearch cluster RED

**Alerts:** `OpenSearchClusterRed` (page), `OpenSearchClusterYellow` (ticket after 30m),
`OpenSearchDiskWatermark`, `FluentBitOutputErrors`.

## What RED means
At least one **primary** shard is unassigned: some index cannot be written or fully searched.
Fluent Bit buffers to disk (`storage.type filesystem`) and retries, so logs are delayed, not lost,
until the buffer limit (`storage.total_limit_size`) is reached - then records are dropped.
YELLOW = only replicas unassigned (normal on a single-node lab cluster with replicas > 0).

## Triage
```bash
# through the API server proxy, no port-forward needed
OS="kubectl get --raw /api/v1/namespaces/logging/services/opensearch-node:9200/proxy"
$OS/_cluster/health?pretty
$OS/_cat/indices?v\&health=red
$OS/_cat/shards?v\&h=index,shard,prirep,state,unassigned.reason,node | grep -v STARTED
$OS/_cluster/allocation/explain?pretty            # the single most useful call
$OS/_cat/allocation?v                             # disk per node
```

## Common causes and fixes
| `allocation/explain` says | Fix |
|---|---|
| disk usage exceeded flood-stage / high watermark | free space: delete oldest indices (`DELETE /logs-k8s-2026.11.01`), check the ISM policy is attached (`GET _plugins/_ism/explain/logs-*`), then `PUT _all/_settings {"index.blocks.read_only_allow_delete": null}` |
| node left the cluster | `kubectl -n logging get pods`; OOMKilled → raise memory/heap (heap = 50% of limit); PVC issues → `kubectl describe pvc` |
| no valid shard copy / corrupted | restore from snapshot; last resort `POST _cluster/reroute` with `allocate_stale_primary` (accepts data loss - get approval) |
| too many shards per node | shards = indices × (1 + replicas); merge daily into larger indices or lower `number_of_shards` in the index template |

## After recovery
- Fluent Bit drains its buffer automatically; watch `fluentbit_output_retries_total` fall.
- Check gaps: compare `_count` per hour around the incident.
- If disk was the cause, revisit `logs.retentionDays` in `observability/environments/*.yaml`.
