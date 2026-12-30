# Monorepo structure

Status: Accepted; scaffold started.

```text
apps/web
packages/contracts
packages/shared
packages/ui
packages/db
 docs
 tests/e2e
 .github/workflows
 package.json / pnpm-workspace.yaml / turbo.json
```

Worker/mobile/desktop/domain/auth/AI/agent/tool/execution/observability packages are deferred until real implementation exists. Apps compose packages; shared contracts do not depend on server frameworks. Quality tasks include dev/build/lint/typecheck/test/e2e and db:types.

The Python-first migration adds apps/core-api for the private FastAPI
service and Python tests. Existing web and shared packages remain intact.
Mandatory Go/gRPC ingress, Rust execution, Python/Go/Redis workers, isolated Python/C++/CUDA training/inference, Tauri desktop, SwiftUI Apple, Kotlin Android and Terraform infrastructure land in their assigned phases. Choose concrete directory paths in implementation PRs; do not claim nonexistent scaffolds. See [TECH_STACK_FINAL.md](TECH_STACK_FINAL.md).
