// Offline only. No database URL, persistent volume, Supabase CLI or project configuration.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { PGlite } from '@electric-sql/pglite'
import { vector } from '@electric-sql/pglite/vector'

const work = mkdtempSync(join(tmpdir(), 'thinkframe-replay-'))
let db = new PGlite({ extensions: { vector } })
const sqlFile = name => readFileSync(new URL(name, import.meta.url), 'utf8')
const target = 'memory-rehearsal'
const applied = []
let current = 'bootstrap'

async function bootstrap() {
  const { rows: [info] } = await db.query(`select current_setting('server_version') as version,
    current_setting('check_function_bodies') as checks, setting as share from pg_config where name='SHAREDIR'`)
  assert.match(info.version, /^17\./)
  assert.equal(info.checks, 'on')
  console.log('PostgreSQL', info.version, 'in memory. Auth, Storage, pgcrypto and Vault are fixtures.')
  // Install SQL-only fixtures into PGlite's virtual filesystem. No migration is filtered.
  for (const name of ['pgcrypto', 'supabase_vault']) {
    const path = info.share + '/extension/' + name
    db.Module.FS.writeFile(path + '.control', "default_version = 'fixture'\n")
    db.Module.FS.writeFile(path + '--fixture.sql', sqlFile(name + '.sql'))
  }
  await db.exec(sqlFile('fixtures.sql'))
  // The recorded baseline already expects Vault before the later IF NOT EXISTS.
  await db.exec('create extension supabase_vault with schema vault')
}

async function stage() {
  current = 'stage after ' + applied.length + ' migrations'
  const dir = join(work, String(applied.length))
  const args = [join(import.meta.dirname, '../stage_migrations.py'), dir]
  if (!applied.length) {
    args.push('--empty-database')
  } else {
    const sql = sqlFile('../read_migration_history.sql').replace(":'target'", '$1::text')
    const { rows: [{snapshot}] } = await db.query(sql, [target])
    assert.equal(snapshot.row_count, applied.length)
    // Use the original file identities witnessed at execution for the two 66000 sources.
    for (const [i, row] of snapshot.migrations.entries()) {
      const source = applied[i]
      assert.equal(row.version, source.staged.slice(0, 14))
      assert.equal(row.name, source.staged.slice(15, -4))
      assert.equal(row.normalized_sha256, source.digest)
      if (source.original.startsWith('20261214066000_')) {
        row.source_git_blob_sha = source.source_git_blob_sha
      }
    }
    const file = dir + '.json'
    writeFileSync(file, JSON.stringify(snapshot), { mode: 0o600 })
    args.push('--history', file, '--pending-for', target)
  }
  execFileSync('python', args, { stdio: ['ignore', 'ignore', 'inherit'] })
  const manifest = JSON.parse(readFileSync(join(dir, 'MIGRATION_SOURCE_MANIFEST.json')))
  if (applied.length) {
    assert.equal(manifest.recorded_count, applied.length)
    assert.equal(manifest.target, target)
  }
  return { dir, sources: manifest.sources }
}

const hash = bytes => createHash('sha256').update(bytes).digest('hex')

async function apply(plan, count) {
  assert.ok(count <= plan.sources.length)
  for (const source of plan.sources.slice(0, count)) {
    current = source.staged
    const bytes = readFileSync(join(plan.dir, 'supabase/migrations', current))
    assert.equal(hash(bytes), source.staged_sha256)
    const sql = bytes.toString('utf8')
    assert.ok(Buffer.from(sql).equals(bytes))
    await db.exec(sql)
    await db.query('insert into supabase_migrations.schema_migrations(version,name,statements) values($1,$2,array[$3::text])',
      [current.slice(0, 14), current.slice(15, -4), sql])
    const digest = hash(sql.replaceAll('\r\n', '\n').replace(/^[ \t\r\n]+|[ \t\r\n]+$/g, ''))
    applied.push({ ...source, digest })
  }
  console.log('Applied', count, 'through', current, 'total', applied.length)
}

async function reopen() {
  // Cross a real database lifetime boundary. The snapshot exists only in this process.
  current = 'reopen after ' + applied.length + ' migrations'
  const snapshot = await db.dumpDataDir('none')
  await db.close()
  db = new PGlite({ extensions: { vector }, loadDataDir: snapshot })
  await db.waitReady
}

async function owners() {
  const { rows } = await db.query(`select w.id, w.created_by, w.name, m.id as membership
    from public.workspaces w join public.workspace_members m on m.workspace_id=w.id
    join public.profiles p on p.user_id=m.user_id where m.user_id=w.created_by
      and w.kind='personal' and m.role='owner' and m.status='active' order by w.id`)
  assert.equal(rows.length, 2)
  assert.notEqual(rows[0].created_by, rows[1].created_by)
  return rows
}

async function inspect(expected) {
  assert.deepEqual(await owners(), expected)
  for (const { id, created_by } of expected) {
    await db.transaction(async tx => {
      await tx.query("select set_config('request.jwt.claim.sub',$1,true)", [created_by])
      await tx.exec('set local role authenticated')
      const { rows } = await tx.query('select id from public.workspaces')
      assert.deepEqual(rows, [{ id }])
    })
  }
  console.log('Both owners retained their profile, workspace and membership and saw only their own workspace.')
  const { rows: [catalog] } = await db.query(sqlFile('catalog.sql'))
  console.log(catalog)
  assert.equal(catalog.invalid_indexes, 0)
  assert.equal(catalog.active_triggers, 2)
  assert.equal(catalog.step_output, true)
  assert.equal(catalog.graph_receipt, true)
  // This historical check is intentionally NOT VALID for pre-existing documents.
  for (const constraint of catalog.unvalidated ?? []) {
    assert.equal(constraint, 'private.knowledge_documents.knowledge_document_retention_bound')
  }
}

async function checkWorkerContracts() {
  // These tests use exception assertions inside DO blocks. PGlite lacks
  // pgTAP, so remove only the exact reporting wrapper and keep the rollback.
  for (const name of ['reviewed_aai_execution', 'bound_aai_dispatch', 'aai_graph_receipts', 'aai_allocation_receipts', 'reviewed_aai_permissions', 'reviewed_source_ranges']) {
    current = name + '.test.sql'
    const source = sqlFile('../../supabase/tests/database/' + current).replaceAll('\r\n', '\n')
    const body = source
      .replace('create extension if not exists pgtap with schema extensions;\nselect plan(1);', '')
      .replace(/^select pass\('[^']+'\);\nselect \* from finish\(\);$/m, '')
    assert.match(body, /^begin;[\s\S]*\ndo \$\w+\$[\s\S]*\nrollback;\s*$/)
    assert.doesNotMatch(body, /pgtap|^select (?:plan|pass)\(/im)
    await db.exec(body)
    console.log('Passed exception assertions from', current)
  }
}

async function rehearse() {
  await bootstrap()
  const full = await stage()
  assert.equal(full.sources[15].staged.slice(0, 14), '20261202162929')
  await apply(full, 16)
  await db.exec(`insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data)
    select gen_random_uuid(), 'user' || i || '@example.test', now(), '{}' from generate_series(1,2) i`)
  const expected = await owners()
  await reopen()
  const pending = await stage()
  assert.deepEqual(pending.sources, full.sources.slice(16))
  assert.equal(pending.sources[0].staged.slice(0, 14), '20261205163000')
  assert.equal(pending.sources[339].staged.slice(0, 14), '20261216017100')
  assert.equal(pending.sources[353].staged.slice(0, 14), '20261216018500')
  await apply(pending, 339)
  current = 'prerequisites for 20261216017100'
  await db.query(`select 'private.route_roots'::regclass,
    'private.objective_clarification_replays'::regclass,
    'public.objective_release_clarifications(uuid,uuid,integer,uuid,text,text,jsonb)'::regprocedure`)
  const upgrade = await stage()
  assert.deepEqual(upgrade.sources, pending.sources.slice(339))
  await apply(upgrade, 15)
  const tail = await stage()
  assert.deepEqual(tail.sources, pending.sources.slice(354))
  assert.equal(tail.sources[0].staged, '20261216018600_aai_graph_receipts.sql')
  await apply(tail, tail.sources.length)
  await reopen()
  const final = await stage()
  assert.equal(final.sources.length, 0)
  current = 'restored catalog and workspace visibility'
  await inspect(expected)
  await checkWorkerContracts()
  assert.deepEqual(await owners(), expected)
  const inventory = applied.map(s => s.staged_sha256 + '  ' + s.staged + '\n').join('')
  console.log('Staged inventory SHA-256', hash(inventory))
  console.log('Reconciled', applied.length, 'identities and SQL digests. Zero pending.')
}

try {
  await rehearse()
} catch (error) {
  console.error(current, error.code, error.message, error.where ?? '', error.position ?? '')
  process.exitCode = 1
} finally {
  try {
    await db.close()
  } finally {
    rmSync(work, { recursive: true, force: true })
  }
}
