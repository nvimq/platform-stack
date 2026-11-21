# Runbook: SLO error budget burn

**Alerts:** `SLOErrorBudgetBurnFast` (page), `SLOErrorBudgetBurnSlow` (ticket).
Rules: `observability/charts/platform-observability/templates/vmrule-slo.yaml`.

## What the alert says
Error budget = `1 - objective` (99.9% → 0.1% of requests may fail over 30 days).
Burn rate = current error ratio / error budget. Burn rate 1 spends exactly the budget in 30 days.

| Alert | Long window | Short window | Burn rate | Budget spent when it fires |
|---|---|---|---|---|
| Fast (page) | 1h | 5m | 14.4 | 2% in 1 hour |
| Fast (page) | 6h | 30m | 6 | 5% in 6 hours |
| Slow (ticket) | 1d | 2h | 3 | 10% in 1 day |
| Slow (ticket) | 3d | 6h | 1 | 10% in 3 days |

Both windows must exceed the threshold: the long one proves it is significant, the short one
proves it is **still happening** (so the alert resolves minutes after the fix).

## Triage
1. Grafana → *Platform overview* → SLO row: which SLO, error ratio per window, budget left.
2. What changed? *Deployments & DORA* dashboard → last deployments of that service; GitLab
   environment page. A deploy within the last hour is the prime suspect - roll back first
   (`helm rollback <release> -n <ns>`), investigate second.
3. Errors by endpoint / status: logs in OpenSearch Dashboards (`k8s_namespace_name:<ns> AND level:error`).
4. Dependencies: PostgreSQL / RabbitMQ alerts firing at the same time?

## Decide
- Page + recent deploy → rollback.
- Page + no deploy → dependency or traffic change; scale out / fail over / shed load.
- Ticket → fix in working hours; if budget is < 25% for the month, freeze risky releases
  (error budget policy).
