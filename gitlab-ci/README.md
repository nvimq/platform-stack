# GitLab CI/CD components

Reusable pipeline building blocks in the [CI/CD components](https://docs.gitlab.com/ci/components/)
format: `templates/<name>/template.yml`, each with a typed `spec: inputs:` header.

| Component | What it does | Key inputs |
|---|---|---|
| `go-test` | `go vet`, `go test -race` via gotestsum (JUnit), Cobertura coverage + gate, golangci-lint; module/build cache keyed on `go.sum` | `go_version`, `working_dir`, `race`, `coverage_min`, `lint` |
| `docker-build` | Rootless BuildKit (`buildctl-daemonless.sh`) - no Docker-in-Docker, no privileged runner; registry layer cache; exports `IMAGE_REF`/`IMAGE_DIGEST` as dotenv | `image_name`, `tag`, `context`, `platforms`, `build_args`, `cache_ref` |
| `helm-deploy` | `helm upgrade --install --wait`; on failure: diagnostics + `helm rollback` to the previous revision (or uninstall a failed first install); `resource_group` per env/release; pushes a deployment event to VictoriaMetrics for the DORA dashboard | `environment`, `release`, `chart`, `namespace`, `values_files`, `kube_context`, `when`, `metrics_url` |
| `review-app` | Namespace + release per MR, `environment.url`, `on_stop` job, `auto_stop_in` | `chart`, `base_domain`, `auto_stop_in` |
| `terraform` | fmt/validate on MR, plan as artifact + MR widget report, apply of the reviewed plan on the default branch (manual by default); OIDC `id_tokens` → AWS web identity / Azure OIDC; GitLab-managed HTTP state with locking or the code's own backend | `root_dir`, `state_name`, `state_backend`, `cloud`, `aws_role_arn`, `auto_apply` |
| `security-scan` | Trivy image scan (GitLab container-scanning report + severity gate), Gitleaks over the MR's commit range (JUnit) | `image_ref`, `fail_on_severity`, `ignore_unfixed`, `scan_image` |

## Publishing

A components catalog must be its own GitLab project with `templates/` at the root. This
directory is that project's content; publish it with e.g.
`git subtree split --prefix gitlab-ci -b ci-components` and push the branch to
`platform/ci-components`, mark the project as a CI/CD Catalog resource and tag releases
(`1.0.0`). Consumers pin a version:

```yaml
include:
  - component: $CI_SERVER_FQDN/platform/ci-components/helm-deploy@1.0.0
    inputs:
      environment: staging
      release: billing-api
      chart: oci://registry.example.com/charts/dotnet-service
      namespace: billing-staging
```

Inside the same project (see the repo root `.gitlab-ci.yml`) the files are included with
`include: local:` + `inputs:` - same templates, no publishing needed (dogfooding).

## Examples

- [`examples/go-service`](examples/go-service/.gitlab-ci.yml) - test → build → scan → review app → staging → manual production.
- [`examples/dotnet-service`](examples/dotnet-service/.gitlab-ci.yml) - .NET 8 on Linux, integration tests with PostgreSQL + RabbitMQ services.
- [`examples/legacy-dotnet-framework`](examples/legacy-dotnet-framework/.gitlab-ci.yml) - .NET Framework 4.8 built on a Windows runner, rolling deploy to IIS over WinRM/HTTPS with health check and rollback ([`Deploy-IisApp.ps1`](examples/legacy-dotnet-framework/deploy/Deploy-IisApp.ps1)).

## Validation

GitLab's own linter (`glab ci lint`, CI Lint API) needs a GitLab instance and a token,
and cannot resolve components that are not published. `scripts/validate_ci.py` is an
offline checker used in CI:

```bash
python gitlab-ci/scripts/validate_ci.py .gitlab-ci.yml gitlab-ci/examples/*/.gitlab-ci.yml
```

It checks spec/body structure, declared-vs-used inputs, input types/options, YAML validity
after interpolation, scalar-only variables (it caught unquoted empty inputs that GitLab
would reject), stages, `needs`, `extends`, `on_stop` and `rules`. It is **not** a full
GitLab schema validation - run `glab ci lint` against a real instance before relying on
a new component.
