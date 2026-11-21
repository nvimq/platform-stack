# platform-stack

Reference platform repository for an organisation that runs **both** Kubernetes services
(Go, .NET 8) **and** legacy Windows Server / IIS / Hyper-V products, on-prem plus cloud.
One repo, six building blocks that are meant to be used together:

| Directory | What | How it is verified here |
|---|---|---|
| [`gitlab-ci/`](gitlab-ci/) | GitLab CI/CD **components**: `go-test`, `docker-build` (rootless BuildKit), `helm-deploy` (rollback + DORA events), `review-app`, `terraform` (OIDC, plan/apply), `security-scan` (Trivy + Gitleaks); example pipelines for Go, .NET 8 and a .NET Framework app deployed to IIS over WinRM | offline validator (`validate_ci.py`), yamllint |
| [`observability/`](observability/) | **Helmfile** (`local`, `prod`): VictoriaMetrics cluster + vmagent + vmalert + Alertmanager + Grafana, OpenSearch + Dashboards + Fluent Bit with ISM retention and index template, alert rules incl. multi-window multi-burn-rate SLOs, dashboards as code | **deployed to kind + smoke test**, kubeconform on both environments |
| [`ansible/`](ansible/) | Roles `linux_baseline`, `windows_baseline` (WinRM HTTPS, windows_exporter, WU policy, Fluent Bit), `iis_site`, `hyperv_host`; inventories incl. WinRM group_vars | **Molecule (Docker) converge + idempotence + verify** for `linux_baseline`; ansible-lint (production profile) + syntax-check for all |
| [`terraform/`](terraform/) | Modules `k8s-team-namespace`, `aws-network`, `hyperv-vm`; `live/` roots with S3 backend + `use_lockfile`, `moved`/`import` examples | `terraform test` with `mock_provider`, validate, tflint |
| [`powershell/`](powershell/) | Module **PlatformOps**: `Get-HostHealth`, `Get-HyperVInventory`, `Restart-UnhealthyService`, `Test-Endpoint` (TLS days left), `Invoke-IISLogRotation` | Pester 5 with mocks (runs on macOS/Linux pwsh), PSScriptAnalyzer clean |
| [`docs/`](docs/) | [Runbooks](docs/runbooks/) for every paging alert, [learning guide (RU)](docs/learn.md) | - |

> **Status, honestly:** personal project started in November 2026 to practise platform
> engineering across Linux and Windows. No production users. Everything Windows-specific
> (Windows roles, Hyper-V module, IIS deploy script, PlatformOps on a real host) is
> **validated statically only** - lint, syntax checks and Pester tests with mocked cmdlets -
> because no Windows host was available. The Linux/Kubernetes parts run for real (kind, Docker).

## Architecture

```mermaid
flowchart LR
  subgraph CI["GitLab CI/CD (components)"]
    T[go-test / dotnet test] --> B[docker-build<br/>rootless BuildKit]
    B --> S[security-scan<br/>Trivy + Gitleaks]
    S --> R[review-app<br/>per MR]
    S --> D[helm-deploy<br/>wait + rollback]
    TF[terraform<br/>plan MR / apply main<br/>OIDC id_tokens]
    W[Windows runner<br/>msbuild + WinRM deploy]
  end

  subgraph K8S["Kubernetes cluster"]
    APP[Go / .NET 8 services]
    subgraph MON["monitoring ns"]
      VMA[vmagent] --> VMI[vminsert] --> VMS[(vmstorage)]
      VMSEL[vmselect] --> VMS
      VMAL[vmalert<br/>VMRule: SLO, hosts,<br/>RabbitMQ, PG, certs] --> VMSEL
      VMAL --> AM[Alertmanager]
      G[Grafana<br/>dashboards as code] --> VMSEL
    end
    subgraph LOG["logging ns"]
      FB[Fluent Bit DaemonSet] --> OS[(OpenSearch<br/>ISM: hot -> delete)]
      OSD[OpenSearch Dashboards] --> OS
      EXP[opensearch exporter]
    end
    NS[team namespaces<br/>quota, RBAC, netpol]
  end

  subgraph ONPREM["On-prem"]
    LIN[Linux hosts<br/>node_exporter + Fluent Bit]
    WIN[Windows / IIS hosts<br/>windows_exporter + Fluent Bit<br/>PlatformOps]
    HV[Hyper-V hosts<br/>vSwitch, VMs from golden VHDX]
  end

  D --> APP
  R --> APP
  D -. deployment events .-> VMI
  W -- WinRM 5986 --> WIN
  TF --> NS
  TF --> AWS[(AWS VPC)]
  TF --> HV
  ANS[Ansible roles] --> LIN & WIN & HV
  VMA -- scrape --> APP & LIN & WIN & HV & EXP
  LIN & WIN -- logs --> OS
  EXP --> OS
```

## 5-minute quickstart

Requirements: Docker (≥ 8 GB RAM for the VM), `kind`, `kubectl`, `helm`, `helmfile`,
`kubeconform`, `terraform`, `tflint`, `ansible-core` + `ansible-lint`, `pwsh`, `uv` (or Python with PyYAML).

```bash
git clone git@github.com:nvimq/platform-stack.git && cd platform-stack

make help            # list targets
make check           # all linters + unit tests (Terraform mocks, Pester) - ~3 min, no cluster

make obs-up          # kind cluster (1 CP + 2 workers) + full observability stack + smoke test (~10 min first run)
kubectl --context kind-platform-stack -n monitoring port-forward svc/vmks-grafana 3000:80
#   http://localhost:3000  admin / admin (local only) -> folder "Platform"
kubectl --context kind-platform-stack -n logging port-forward svc/opensearch-dashboards 5601:5601
#   http://localhost:5601  index pattern logs-k8s-*

make tf-kind-apply   # optional: create team namespaces on the same kind cluster with Terraform
make test-molecule   # optional: converge linux_baseline in a systemd container (~5 min)
make obs-down        # delete the cluster
```

## Repository map

```
gitlab-ci/       templates/<component>/template.yml, examples/, scripts/validate_ci.py
observability/   helmfile.yaml.gotmpl, environments/{local,prod}.yaml, values/, charts/{platform-observability,opensearch-bootstrap}, scripts/smoke.sh
ansible/         roles/{linux_baseline,windows_baseline,iis_site,hyperv_host}, inventories/example, playbooks/
terraform/       modules/{k8s-team-namespace,aws-network,hyperv-vm}, live/{k8s-teams,aws-network}
powershell/      PlatformOps/ (module), tests/ (Pester), build.ps1
docs/            runbooks/, learn.md
.github/workflows/ci.yml   GitHub Actions (this repo is hosted on GitHub)
.gitlab-ci.yml             the same checks as a GitLab pipeline built from ./gitlab-ci components
```

## Design decisions (short)

- **VictoriaMetrics cluster even locally** - the same vminsert/vmselect/vmstorage topology in
  kind and prod; only replica counts differ (`environments/*.yaml`).
- **Alert rules and dashboards live in a chart** (`platform-observability`) and are deployed
  like any app: reviewed in MRs, rendered in CI, never edited in the UI.
- **SLO alerts are multi-window multi-burn-rate** (Google SRE Workbook): page at 14.4×/6×,
  ticket at 3×/1×, each with a short confirmation window so alerts resolve fast.
- **Fluent Bit buffers to disk** and OpenSearch retention is enforced by **ISM** with an
  `ism_template`, so new daily indices are covered automatically.
- **Deploys are serialized** per environment with `resource_group` and **roll back**
  automatically; each deploy emits an event that feeds the DORA dashboard.
- **Windows is managed like Linux**: WinRM over HTTPS (Kerberos), idempotent PowerShell in
  Ansible (`$Ansible.Changed`), metrics via windows_exporter, logs via Fluent Bit.
- **Terraform modules ship with tests** using `mock_provider` - no cloud account required
  to change them safely.

## Known limitations

See the end of [docs/learn.md](docs/learn.md#ограничения-и-что-дальше) - in short: Windows
parts are not exercised on real hosts; the GitLab pipelines are validated offline, not on a
GitLab instance; prod values render and validate but were never deployed; OpenSearch
security is disabled in the `local` environment.

## License

[MIT](LICENSE)
