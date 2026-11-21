SHELL := /usr/bin/env bash
.SHELLFLAGS := -euo pipefail -c
.DEFAULT_GOAL := help

KIND_CLUSTER  ?= platform-stack
KUBE_CONTEXT  ?= kind-$(KIND_CLUSTER)
OBS_ENV       ?= local
TF_MODULES    := terraform/modules/k8s-team-namespace terraform/modules/aws-network terraform/modules/hyperv-vm
TF_ROOTS      := terraform/live/k8s-teams terraform/live/aws-network
CRD_CATALOG   := https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json
PYTHON        ?= uv run --quiet --with pyyaml python
# One provider download shared by every module/root (the AWS provider alone is ~700 MB).
export TF_PLUGIN_CACHE_DIR ?= $(HOME)/.terraform.d/plugin-cache

.PHONY: help
help: ## Show targets
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2}'

## ---------------------------------------------------------------- aggregate
.PHONY: lint test check
lint: lint-yaml lint-ci lint-helm lint-ansible lint-terraform lint-powershell ## All static checks
test: test-terraform test-powershell ## Unit tests (no cluster needed)
check: lint test ## lint + test (what CI runs, minus molecule)

## ---------------------------------------------------------------- yaml / ci
.PHONY: lint-yaml lint-ci
lint-yaml: ## yamllint the whole repo
	yamllint -s .

lint-ci: ## Validate GitLab CI components + pipelines offline
	$(PYTHON) gitlab-ci/scripts/validate_ci.py .gitlab-ci.yml gitlab-ci/examples/*/.gitlab-ci.yml

## ---------------------------------------------------------------- observability
.PHONY: lint-helm obs-template obs-up obs-smoke obs-down
lint-helm: ## helmfile lint + render both environments + kubeconform
	cd observability && for env in local prod; do \
	  helmfile -e $$env lint; \
	  helmfile -e $$env template --skip-tests > /tmp/platform-stack-$$env.yaml; \
	  kubeconform -strict -summary -ignore-missing-schemas \
	    -schema-location default -schema-location '$(CRD_CATALOG)' /tmp/platform-stack-$$env.yaml; \
	done

obs-up: ## Create kind cluster, deploy the observability stack, run smoke test
	kind get clusters | grep -qx $(KIND_CLUSTER) || kind create cluster --config observability/kind-config.yaml --wait 120s
	cd observability && helmfile --kube-context $(KUBE_CONTEXT) -e $(OBS_ENV) sync
	KUBE_CONTEXT=$(KUBE_CONTEXT) observability/scripts/smoke.sh

obs-smoke: ## Re-run the smoke test against the running stack
	KUBE_CONTEXT=$(KUBE_CONTEXT) observability/scripts/smoke.sh

obs-down: ## Delete the kind cluster
	kind delete cluster --name $(KIND_CLUSTER)

## ---------------------------------------------------------------- ansible
.PHONY: lint-ansible test-molecule
lint-ansible: ## ansible-lint + syntax-check all playbooks
	cd ansible && ansible-lint && for p in playbooks/*.yml; do ansible-playbook --syntax-check $$p; done

test-molecule: ## Molecule (docker) for linux_baseline
	cd ansible/roles/linux_baseline && molecule test

## ---------------------------------------------------------------- terraform
.PHONY: lint-terraform test-terraform tf-kind-apply
lint-terraform: ## fmt check, validate every module/root, tflint
	mkdir -p "$$TF_PLUGIN_CACHE_DIR"
	terraform fmt -check -recursive terraform
	for d in $(TF_MODULES) $(TF_ROOTS); do \
	  (cd $$d && terraform init -backend=false -input=false >/dev/null && terraform validate); \
	done
	cd terraform && tflint --init --config=$$PWD/.tflint.hcl >/dev/null && for d in $(TF_MODULES) $(TF_ROOTS); do \
	  tflint --chdir=../$$d --config=$$PWD/.tflint.hcl; \
	done

test-terraform: ## terraform test (mock providers)
	mkdir -p "$$TF_PLUGIN_CACHE_DIR"
	for d in terraform/modules/k8s-team-namespace terraform/modules/aws-network; do \
	  (cd $$d && terraform init -backend=false -input=false >/dev/null && terraform test); \
	done

tf-kind-apply: ## Apply live/k8s-teams to the kind cluster (real end-to-end demo)
	cd terraform/live/k8s-teams && terraform init -input=false && terraform apply -auto-approve -var kube_context=$(KUBE_CONTEXT)

## ---------------------------------------------------------------- powershell
.PHONY: lint-powershell test-powershell
lint-powershell: ## PSScriptAnalyzer
	pwsh -NoProfile -File powershell/build.ps1 -Task Lint

test-powershell: ## Pester (mocked Windows cmdlets)
	pwsh -NoProfile -File powershell/build.ps1 -Task Test
