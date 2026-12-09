# Contributing

Thank you for your interest in improving this project. This guide describes the
development workflow and the quality gates every change is expected to meet.

## Repository layout

| Path | Contents |
|------|----------|
| `src/backend/` | Asynchronous FastAPI microservice |
| `src/frontend/` | Vite + TypeScript static client |
| `terraform/` | Modular AWS infrastructure as code |
| `k8s/` | Kustomize base, dev overlay, monitoring overlay |
| `observability/` | Prometheus and Grafana configuration |
| `.github/` | CI/CD workflows and dependency automation |

## Development setup

### Backend

```bash
cd src/backend
python -m venv .venv
. .venv/Scripts/activate          # Git Bash on Windows; use bin/activate on Unix
pip install -r requirements-dev.txt
cp .env.example .env               # set MONGODB_URI and MONGODB_DB_NAME
uvicorn app.main:app --reload
```

### Frontend

```bash
cd src/frontend
npm install
npm run dev                        # proxies /api and /health to localhost:8000
```

### Full stack

```bash
docker compose up --build
docker compose --profile observability up --build   # with Prometheus and Grafana
```

## Quality gates

A change must pass the same gates the CI pipeline enforces. Run them locally
before opening a pull request. With GNU make installed, `make check` runs every
gate; `pre-commit install` wires a subset (formatting, secret scan, backend lint)
to run automatically on each commit.

Backend (`src/backend/`):

```bash
ruff check .
mypy app tests
pytest
```

Frontend (`src/frontend/`):

```bash
npm run lint
npm run typecheck
npm test
npm run build
```

Infrastructure and manifests, when touched:

```bash
make validate      # terraform fmt, validate and tests for every root, kustomize renders
make infra-lint    # tflint and trivy
make infra-plan    # plan against origin/main on the AWS emulator
make infra-apply   # apply as the CI apply role on the emulator, with IAM enforced
make infra-drift   # change the stack outside Terraform; detect and reconcile it
make platform      # deploy the platform on kind with Terraform, smoke test, destroy
make infra-local   # every Infrastructure workflow job, in CI order
```

The test suites are hermetic and require no database or cloud credentials.

## Commit and pull request conventions

- Commits follow [Conventional Commits](https://www.conventionalcommits.org/):
  `feat`, `fix`, `docs`, `refactor`, `test`, `ci`, `build`, `chore`.
- Keep each pull request scoped to a single concern.
- Branch from `main`, open a pull request, and ensure the CI pipeline is green.
  The pull request template lists the expected checks; code owners are requested
  for review automatically.
- Do not introduce secrets, credentials, tokens, or private hosts. Configuration
  is injected at runtime through environment variables and Kubernetes Secrets.
  A secret scan runs on every change.

## Releases

A release is an annotated `vX.Y.Z` tag on `main`. Before tagging, set the same
version in every component, because the services report it at runtime:

- `src/backend` and `src/audit`: `version` in `pyproject.toml` and
  `__version__` in `app/__init__.py`
- `src/frontend`: `version` in `package.json` and `package-lock.json`
- `docs/api/openapi.json`: regenerate with `make openapi`

The release workflow refuses to publish a component whose declared version
differs from the tag. It then publishes the three images to GHCR with
provenance and an SBOM, and creates the GitHub Release.

## Security

Report vulnerabilities privately as described in [SECURITY.md](SECURITY.md), not
through public issues or pull requests.
