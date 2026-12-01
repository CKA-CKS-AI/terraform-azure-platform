# Opella Azure platform

This repository deploys the Azure workload foundation from GitHub Actions. Terraform is not intended to be run from a developer workstation. Pull requests run validation checks; a merge to `main` creates a plan and applies that exact reviewed plan after GitHub Environment approval.

The execution model, required values, state strategy, resource flow, and foundation prerequisites are documented in [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md).

The active Terraform root is [infrastructure/](infrastructure/). The repository contains one deployable platform path; obsolete duplicate roots were removed to prevent drift and invalid configurations from entering review.
