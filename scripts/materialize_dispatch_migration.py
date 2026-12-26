"""Create the source-only dispatch migration using the installed Supabase CLI.

Never applies a migration, contacts a database, or starts a service.
Run from a working checkout with the approved CLI already installed.
"""
import shutil
import subprocess
from pathlib import Path


def main():
    root = Path(__file__).resolve().parents[1]
    migrations = root / "supabase" / "migrations"
    source = (root / "infra" / "dispatch" / "outbox.sql").read_bytes()
    pattern = "*_durable_dispatch_outbox.sql"
    present = list(migrations.glob(pattern))
    if len(present) == 1 and present[0].read_bytes() == source:
        print("Dispatch migration source already present:", present[0].name)
        return
    if present:
        raise SystemExit("Existing dispatch migration differs; reconcile it explicitly.")
    cli = shutil.which("supabase")
    if cli is None:
        raise SystemExit("Install the repository-approved Supabase CLI first.")
    subprocess.run([cli, "migration", "new", "durable_dispatch_outbox"], cwd=root, check=True)
    created = list(migrations.glob(pattern))
    if len(created) != 1 or not created[0].is_file() or created[0].is_symlink():
        raise SystemExit("Unexpected CLI migration output; no SQL written.")
    path = created[0]
    if path.read_bytes().strip():
        raise SystemExit("Refusing to overwrite nonempty migration output.")
    other = sorted(p.name for p in migrations.glob("*.sql") if p != path)
    if other and path.name <= other[-1]:
        raise SystemExit("Local clock or migration order is invalid; reconcile the empty file explicitly.")
    path.write_bytes(source)
    print("Generated forward migration:", path.name)
    print("Review and commit the generated file; no database was changed.")


if __name__ == "__main__":
    main()
