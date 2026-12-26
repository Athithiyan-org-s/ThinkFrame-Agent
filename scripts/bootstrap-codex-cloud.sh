#!/usr/bin/env bash
# Explicit development environment setup for Linux x86-64 or ARM64.
# No services, tests, migrations, deployments, hosted linking or GPU workloads are started.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

thinkframe_python="${THINKFRAME_SETUP_PYTHON:-python3.13}"
if ! command -v "$thinkframe_python" >/dev/null 2>&1; then
    echo "Python 3.13 is required by the ThinkFrame development container." >&2
    exit 1
fi

"$thinkframe_python" -m venv .venv
.venv/bin/python -m pip install --disable-pip-version-check -r apps/core-api/requirements-web.txt

# Use the repository-pinned pnpm version without trying to write Corepack
# shims into a system-owned Node installation in the Codespaces container.
if command -v corepack >/dev/null 2>&1; then
    corepack pnpm install --frozen-lockfile
else
    npm exec --yes --package pnpm@10.22.0 -- pnpm install --frozen-lockfile
fi

# Keep the Supabase CLI wrapper outside the repository. It uses the supported
# npm-distributed v2 CLI and does not commit generated credentials or binaries.
mkdir -p "$HOME/.local/bin"
cat > "$HOME/.local/bin/supabase" <<'SUPABASE_WRAPPER'
#!/usr/bin/env bash
set -euo pipefail
exec npx --yes supabase@2 "$@"
SUPABASE_WRAPPER
chmod 0755 "$HOME/.local/bin/supabase"
"$HOME/.local/bin/supabase" --version

printf '\nThinkFrame development toolchain:\n'
"$thinkframe_python" --version
node --version
if command -v corepack >/dev/null 2>&1; then
    corepack pnpm --version
else
    npm exec --yes --package pnpm@10.22.0 -- pnpm --version
fi
go version
rustc --version
cargo --version
terraform version
docker --version
docker compose version

printf '\nBootstrap complete. Start local Supabase explicitly with: supabase start\n'
