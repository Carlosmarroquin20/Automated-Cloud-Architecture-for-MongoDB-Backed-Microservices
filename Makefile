# Developer task shortcuts. Targets mirror the CI quality gates so local runs and
# the pipeline enforce the same checks. Requires GNU make.

.DEFAULT_GOAL := help
.PHONY: help install lint typecheck test contract openapi check up down observability-up validate state-verify infra-lint infra-plan infra-apply infra-drift images platform infra-local

BACKEND := src/backend
AUDIT := src/audit
FRONTEND := src/frontend

help: ## Show available targets
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  %-18s %s\n", $$1, $$2}'

install: ## Install backend and frontend dependencies
	cd $(BACKEND) && pip install -r requirements-dev.txt
	cd $(AUDIT) && pip install -r requirements-dev.txt
	cd $(FRONTEND) && npm ci

lint: ## Lint the Python services (ruff) and frontend (eslint)
	cd $(BACKEND) && ruff check .
	cd $(AUDIT) && ruff check .
	cd $(FRONTEND) && npm run lint

typecheck: ## Type-check the Python services (mypy) and frontend (tsc)
	cd $(BACKEND) && mypy app tests scripts
	cd $(AUDIT) && mypy app tests
	cd $(FRONTEND) && npm run typecheck

test: ## Run the Python service (pytest) and frontend (vitest) suites
	cd $(BACKEND) && pytest -q
	cd $(AUDIT) && pytest -q
	cd $(FRONTEND) && npm test

contract: ## Fail if the OpenAPI or AsyncAPI contract no longer matches the code
	cd $(BACKEND) && python scripts/export_openapi.py --check
	cd $(BACKEND) && pytest -q tests/test_asyncapi_contract.py

openapi: ## Regenerate the committed OpenAPI contract (docs/api/openapi.json)
	cd $(BACKEND) && python scripts/export_openapi.py

check: lint typecheck test contract ## Run every quality gate

up: ## Start the full stack (docker compose)
	docker compose up --build

down: ## Stop the stack and remove volumes
	docker compose down -v

observability-up: ## Start the stack with Prometheus and Grafana
	docker compose --profile observability up --build

validate: ## Validate and test Terraform (>= 1.11), validate Kubernetes manifests
	terraform -chdir=terraform fmt -check -recursive
	terraform -chdir=terraform init -backend=false -input=false >/dev/null
	terraform -chdir=terraform validate -no-color
	terraform -chdir=terraform test -no-color
	terraform -chdir=terraform/bootstrap init -backend=false -input=false >/dev/null
	terraform -chdir=terraform/bootstrap validate -no-color
	terraform -chdir=terraform/bootstrap test -no-color
	terraform -chdir=terraform/kind/cluster init -backend=false -input=false >/dev/null
	terraform -chdir=terraform/kind/cluster validate -no-color
	terraform -chdir=terraform/kind/platform init -backend=false -input=false >/dev/null
	terraform -chdir=terraform/kind/platform validate -no-color
	kubectl kustomize k8s/base >/dev/null
	kubectl kustomize k8s/overlays/dev >/dev/null
	kubectl kustomize k8s/monitoring >/dev/null

state-verify: ## Prove the S3 state backend and locking against the AWS emulator (Linux shell, Docker or AWS_EMULATOR_RUNTIME=process)
	eval "$$(scripts/aws-emulator.sh up)" && scripts/verify-remote-state.sh; status=$$?; scripts/aws-emulator.sh down; exit $$status

infra-lint: ## Lint the Terraform code (tflint) and gate it on HIGH/CRITICAL misconfigurations (trivy)
	cd terraform && tflint --init --config="$(CURDIR)/terraform/.tflint.hcl" && tflint --recursive --config="$(CURDIR)/terraform/.tflint.hcl"
	trivy config --severity CRITICAL,HIGH --exit-code 1 terraform

PLAN_BASE ?= origin/main
infra-plan: ## Plan both stacks against PLAN_BASE (default origin/main) on the AWS emulator and print the summary
	eval "$$(scripts/aws-emulator.sh up)" && scripts/terraform-plan.sh .terraform-plan $(PLAN_BASE) && scripts/terraform-plan-summary.sh .terraform-plan; status=$$?; scripts/aws-emulator.sh down; exit $$status

APPLY_BASE ?= origin/main
infra-apply: ## Apply APPLY_BASE, then HEAD, as the CI apply role on the AWS emulator with IAM enforced; read back and destroy
	eval "$$(scripts/aws-emulator.sh up)" && scripts/terraform-apply.sh $(APPLY_BASE); status=$$?; scripts/aws-emulator.sh down; exit $$status

infra-drift: ## Change the stack outside Terraform on the AWS emulator; the plan role must report it, the apply role reconcile it
	eval "$$(scripts/aws-emulator.sh up)" && scripts/terraform-drift.sh; status=$$?; scripts/aws-emulator.sh down; exit $$status

images: ## Build the three service images under the tags the kind platform loads
	docker build -t mongodb-microservice-backend:latest $(BACKEND)
	docker build -t mongodb-microservice-frontend:latest $(FRONTEND)
	docker build -t mongodb-microservice-audit:latest $(AUDIT)

platform: images ## Deploy the platform on a new kind cluster with Terraform, smoke test it, destroy it (KEEP_PLATFORM=1 keeps it)
	scripts/platform-deploy.sh

infra-local: infra-lint infra-plan infra-apply infra-drift platform ## Run every Infrastructure and Drift job locally, in the order CI runs them
