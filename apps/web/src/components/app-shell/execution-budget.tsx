'use client';
import BillingPanel from './billing-panel';
import { useState } from 'react';
import {
  roleReport,
  type RoleReport,
  jobKinds,
  governedRoles,
  type QuoteAction,
  capacityReport,
  type CapacityReport,
  statementResponse,
  type StatementResponse,
  policyReport,
  type PolicyReport,
} from '@/lib/execution-policy';

export default function ExecutionBudget({
  workspaceId,
}: {
  workspaceId: string;
}) {
  const [report, setReport] = useState<PolicyReport | null>(null);
  const [limit, setLimit] = useState('');
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  async function load(edit = false) {
    setBusy(true);
    setMessage('');
    try {
      const request = {
        workspace_id: workspaceId,
        ...(edit && report
          ? {
              revision: report.revision,
              daily_jobs: limit === '' ? null : Number(limit),
            }
          : {}),
      };
      const response = await fetch('/api/ai/execution-policy', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        cache: 'no-store',
        body: JSON.stringify(request),
        signal: AbortSignal.timeout(17000),
      });
      if (!response.ok) throw Error();
      const data = policyReport.parse((await response.json()).data);
      setReport(data);
      setLimit(data.daily_jobs?.toString() ?? '');
      if (edit) setMessage('Job limit updated.');
    } catch {
      setReport(null);
      setMessage('Policy unavailable or changed. Refresh before editing.');
    } finally {
      setBusy(false);
    }
  }
  return (
    <section aria-label="Durable execution">
      <CapacityPanel key={workspaceId} workspaceId={workspaceId} />
      <RoleAdmission key={'roles' + workspaceId} workspaceId={workspaceId} />
      <Statements workspaceId={workspaceId} />
      <BillingPanel key={'billing' + workspaceId} workspace={workspaceId} />
      <h3>Daily job budget</h3>
      <button type="button" disabled={busy} onClick={() => void load()}>
        Refresh job usage
      </button>
      <p role="status">{message}</p>
      {report && (
        <>
          <p>
            {report.day} UTC · {report.admissions} jobs admitted ·{' '}
            {report.daily_jobs ?? 'No additional'} daily limit
          </p>
          <p>
            All durable jobs count, including cancelled jobs. Provider quotas
            still apply.
          </p>
          <table>
            <caption>Retained jobs submitted today</caption>
            <thead>
              <tr>
                {[
                  'Kind',
                  'Jobs',
                  'Active',
                  'Succeeded',
                  'Failed',
                  'Mean time to finish',
                ].map((title) => (
                  <th key={title} scope="col">
                    {title}
                  </th>
                ))}
              </tr>
            </thead>
            <tbody>
              {report.activity.map((row) => (
                <tr key={row.kind}>
                  <th scope="row">{row.kind}</th>
                  <td>{row.retained}</td>
                  <td>{row.active}</td>
                  <td>{row.succeeded}</td>
                  <td>{row.failed}</td>
                  <td>
                    {row.mean_completion_ms == null
                      ? '—'
                      : row.mean_completion_ms + ' ms'}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
          {report.can_edit && (
            <form
              onSubmit={(event) => {
                event.preventDefault();
                if (
                  confirm(
                    'Change admission for all workspace members and scheduled jobs?',
                  )
                )
                  void load(true);
              }}
            >
              <label>
                New daily limit (zero pauses admission, blank removes this
                limit)
                <input
                  type="number"
                  min={0}
                  max={100000}
                  step={1}
                  value={limit}
                  onChange={(event) => setLimit(event.target.value)}
                  disabled={busy}
                />
              </label>
              <button disabled={busy}>Apply job limit</button>
            </form>
          )}
          <details>
            <summary>Recent changes</summary>
            {report.changes.map((row) => (
              <p key={row.revision}>
                v{row.revision} · {row.changed_at} ·{' '}
                {row.changed_by ?? 'Former account'} ·{' '}
                {row.daily_jobs ?? 'Limit removed'}
              </p>
            ))}
          </details>
        </>
      )}
    </section>
  );
}

function Statements({ workspaceId }: { workspaceId: string }) {
  const [report, setReport] = useState<StatementResponse | null>(null);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  async function load(change = false, month?: string, quote?: QuoteAction) {
    setBusy(true);
    setMessage('');
    try {
      const response = await fetch('/api/ai/workspace-statement', {
        method: 'POST',
        cache: 'no-store',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          workspace_id: workspaceId,
          ...(change && report
            ? {
                revision: report.revision,
                ...(quote
                  ? { quote }
                  : month
                    ? { issue_month: month }
                    : { enabled: !report.enabled }),
              }
            : {}),
        }),
        signal: AbortSignal.timeout(17000),
      });
      if (!response.ok) throw Error();
      setReport(statementResponse.parse((await response.json()).data));
    } catch {
      setReport(null);
      setMessage('Subscription unavailable. Refresh before editing.');
    } finally {
      setBusy(false);
    }
  }
  return (
    <details>
      <summary>Monthly verified usage statements</summary>
      <p>
        Free workspace reporting only. Months use the receipt date in UTC.
        Pending and unverified costs are excluded.
      </p>
      <button type="button" disabled={busy} onClick={() => void load()}>
        Refresh subscription
      </button>
      <p role="status">{message}</p>
      {report && (
        <>
          <p>
            {report.enabled ? 'Subscribed' : 'Inactive'} · No payments or model
            access included
          </p>
          {report.can_edit && (
            <button
              type="button"
              disabled={busy}
              onClick={() => {
                if (
                  confirm('Change workspace reporting for all administrators?')
                )
                  void load(true);
              }}
            >
              {report.enabled
                ? 'Cancel reporting subscription'
                : 'Subscribe to free reports'}
            </button>
          )}
          <QuoteLedger
            report={report}
            busy={busy}
            submit={(action) => void load(true, undefined, action)}
          />
          {report.documents.map((doc) => (
            <article key={doc.id}>
              <p>
                {doc.month} · Issued {new Date(doc.issued_at).toLocaleString()}{' '}
                · {doc.summary.receipts} verified receipts · No amount due
              </p>
              <a
                download={'thinkframe-' + doc.month + '.json'}
                href={
                  'data:application/json,' +
                  encodeURIComponent(
                    JSON.stringify(
                      { workspace_id: workspaceId, ...doc },
                      null,
                      2,
                    ),
                  )
                }
              >
                Download issued statement
              </a>
            </article>
          ))}
          {report.enabled &&
            (report.statements.length ? (
              <>
                <table>
                  <caption>
                    Last twelve months with independent evidence
                  </caption>
                  <thead>
                    <tr>
                      {[
                        'Month',
                        'Receipts',
                        'Input',
                        'Output',
                        'Total tokens',
                        'Verified cost',
                      ].map((h) => (
                        <th scope="col" key={h}>
                          {h}
                        </th>
                      ))}
                    </tr>
                  </thead>
                  <tbody>
                    {report.statements.map((row) => (
                      <tr key={row.month}>
                        <th scope="row">{row.month}</th>
                        <td>{row.receipts}</td>
                        <td>{row.input_tokens}</td>
                        <td>{row.output_tokens}</td>
                        <td>{row.total_tokens}</td>
                        <td>
                          Zero
                          {report.can_edit &&
                            row.month < report.current_month &&
                            !report.documents.some(
                              (d) => d.month === row.month,
                            ) && (
                              <button
                                type="button"
                                disabled={busy}
                                onClick={() => {
                                  if (
                                    confirm(
                                      'Save an immutable internal statement of verified receipts for ' +
                                        row.month +
                                        '? No payment will be initiated.',
                                    )
                                  )
                                    void load(true, row.month);
                                }}
                              >
                                Issue statement
                              </button>
                            )}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
                <a
                  download="thinkframe-statements.json"
                  href={
                    'data:application/json,' +
                    encodeURIComponent(JSON.stringify(report.statements))
                  }
                >
                  Download records
                </a>
              </>
            ) : (
              <p>No verified receipts for this period.</p>
            ))}
        </>
      )}
    </details>
  );
}

function CapacityPanel({ workspaceId }: { workspaceId: string }) {
  const [report, setReport] = useState<CapacityReport | null>(null);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  async function load(form?: FormData) {
    if (busy) return;
    setBusy(true);
    setMessage('');
    const number = (key: string) =>
      form?.get(key) === '' ? null : Number(form?.get(key));
    try {
      const command = {
        workspace_id: workspaceId,
        scope: 'capacity',
        timeline: true,
        ...(form && report
          ? {
              revision: report.revision,
              monthly: number('monthly'),
              member_daily: number('member_daily'),
            }
          : {}),
      };
      const response = await fetch('/api/ai/execution-policy', {
        method: 'POST',
        cache: 'no-store',
        redirect: 'error',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(command),
        signal: AbortSignal.timeout(17000),
      });
      if (!response.ok) throw Error();
      const value = capacityReport.parse((await response.json()).data);
      if (value.workspace_id !== workspaceId) throw Error();
      setReport(value);
      if (form) setMessage('Capacity policy saved.');
    } catch {
      setReport(null);
      setMessage(
        'Capacity unavailable or changed. Refresh before saving again.',
      );
    } finally {
      setBusy(false);
    }
  }
  return (
    <details>
      <summary>Monthly capacity and local agent usage</summary>
      <button type="button" disabled={busy} onClick={() => void load()}>
        Refresh capacity
      </button>
      <p role="status">{message}</p>
      {report && (
        <>
          <p>
            {report.day} UTC · {report.month_admitted} admissions this month ·
            highest daily admissions by one member today {report.peak_member}
          </p>
          {report.compute && (
            <section aria-label="Compute occupancy">
              <h4>Registered compute</h4>
              <p>
                Retained leases started this UTC month. Reserved time excludes
                utilization measurements and charges.
              </p>
              {!report.compute.length ? (
                <p>No recorded leases.</p>
              ) : (
                <>
                  <ul>
                    {report.compute.map((r) => (
                      <li key={r.workload + r.device_class}>
                        {r.workload} · {r.device_class} · {r.attempts} attempts
                        · {r.active} active · {r.succeeded} succeeded ·{' '}
                        {r.interrupted} interrupted · {r.lease_ms} ms reserved
                      </li>
                    ))}
                  </ul>
                  <a
                    download="thinkframe-compute.json"
                    href={
                      'data:application/json,' +
                      encodeURIComponent(
                        JSON.stringify({
                          workspace_id: report.workspace_id,
                          day: report.day,
                          compute: report.compute,
                        }),
                      )
                    }
                  >
                    Export occupancy
                  </a>
                </>
              )}
            </section>
          )}
          {report.daily_counts && (
            <section aria-label="Month to date admissions">
              <p role="status">
                Workspace capacity · {report.status?.replaceAll('_', ' ')} ·{' '}
                {report.remaining_today ?? 'uncapped'} remaining today ·{' '}
                {report.remaining_month ?? 'uncapped'} remaining this month
              </p>
              {report.even_daily_share != null && (
                <p>
                  Splitting the remaining monthly allowance evenly from now
                  through month end gives {report.even_daily_share} jobs per
                  day, rounded down.
                </p>
              )}
              <p>
                UTC ledger of durable jobs. A warning starts at 90% of either
                workspace ceiling. Member, role and provider limits still apply.
              </p>
              <details>
                <summary>Daily admissions</summary>
                <table>
                  <thead>
                    <tr>
                      <th>Date</th>
                      <th>Jobs</th>
                      <th>Relative to busiest day</th>
                    </tr>
                  </thead>
                  <tbody>
                    {report.daily_counts.map((jobs, i) => (
                      <tr key={i}>
                        <th scope="row">
                          {report.day.slice(0, 8) +
                            String(i + 1).padStart(2, '0')}
                        </th>
                        <td>{jobs}</td>
                        <td>
                          <meter
                            aria-label="Admissions relative to peak"
                            value={jobs}
                            min={0}
                            max={Math.max(1, ...(report.daily_counts ?? []))}
                          >
                            {jobs}
                          </meter>
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </details>
            </section>
          )}
          <p>
            Monthly workspace ceiling {report.monthly ?? 'unset'} · daily
            ceiling for each member {report.member_daily ?? 'unset'}
          </p>
          {report.can_edit && (
            <form
              key={report.revision}
              onSubmit={(event) => {
                event.preventDefault();
                if (
                  confirm(
                    'Apply these ceilings to all new durable jobs, including schedules?',
                  )
                )
                  void load(new FormData(event.currentTarget));
              }}
            >
              <p>
                Zero pauses admissions. Blank removes this ceiling. Workspace
                and provider limits still apply.
              </p>
              <label>
                Workspace jobs per month
                <input
                  name="monthly"
                  type="number"
                  min="0"
                  max="3100000"
                  defaultValue={report.monthly ?? ''}
                />
              </label>
              <label>
                Jobs per member per day
                <input
                  name="member_daily"
                  type="number"
                  min="0"
                  max="100000"
                  defaultValue={report.member_daily ?? ''}
                />
              </label>
              <button disabled={busy}>Save ceilings</button>
            </form>
          )}
          <table>
            <caption>
              Retained successful local steps submitted today, excluding planner
              calls
            </caption>
            <thead>
              <tr>
                <th>Role</th>
                <th>Calls</th>
                <th>Input tokens</th>
                <th>Output tokens</th>
              </tr>
            </thead>
            <tbody>
              {report.roles.map((row) => (
                <tr key={row.role}>
                  <th scope="row">{row.role}</th>
                  <td>{row.calls}</td>
                  <td>{row.inputs}</td>
                  <td>{row.outputs}</td>
                </tr>
              ))}
            </tbody>
          </table>
          {!report.roles.length && (
            <p>No retained role activity for this period.</p>
          )}
          <details>
            <summary>Recent capacity changes</summary>
            {report.history.map((row) => (
              <p key={row.revision}>
                {row.changed_at} · {row.changed_by ?? 'Former account'} ·
                monthly {row.monthly ?? 'unset'} · per member{' '}
                {row.member_daily ?? 'unset'}
              </p>
            ))}
          </details>
        </>
      )}
    </details>
  );
}

function QuoteLedger({
  report,
  busy,
  submit,
}: {
  report: StatementResponse;
  busy: boolean;
  submit: (action: QuoteAction) => void;
}) {
  const [name, setName] = useState('');
  const [currency, setCurrency] = useState<'USD' | 'EUR' | 'GBP' | 'INR'>(
    'USD',
  );
  const [seats, setSeats] = useState('1');
  const [price, setPrice] = useState('');
  const [document, setDocument] = useState('');
  const available = report.documents.filter(
    (doc) =>
      !report.quotes.some(
        (row) => !row.voided_at && row.statement_id === doc.id,
      ),
  );
  const selected = available.find((doc) => doc.id === document);
  const valid =
    selected &&
    name.trim() &&
    /^[1-9]\d{0,5}$/.test(seats) &&
    Number(seats) <= 100000 &&
    /^\d{1,9}$/.test(price) &&
    Number(price) <= 100000000;
  function money(value: number, unit: string) {
    return new Intl.NumberFormat(undefined, {
      style: 'currency',
      currency: unit,
    }).format(value / 100);
  }
  return (
    <details>
      <summary>Internal subscription estimates</summary>
      <p>
        Use your own monthly seat price to prepare a pro forma estimate against
        an issued reporting period. No payment, tax calculation, plan activation
        or change in AI access.
      </p>
      {report.enabled && report.can_edit && available.length > 0 && (
        <fieldset disabled={busy}>
          <legend>Estimate a monthly plan</legend>
          <label>
            Period
            <select
              value={document}
              onChange={(e) => setDocument(e.target.value)}
            >
              <option value="">Select an issued statement</option>
              {available.map((doc) => (
                <option key={doc.id} value={doc.id}>
                  {doc.month}
                </option>
              ))}
            </select>
          </label>
          <label>
            Plan name
            <input
              maxLength={80}
              value={name}
              onChange={(e) => setName(e.target.value)}
            />
          </label>
          <label>
            Seats
            <input
              inputMode="numeric"
              value={seats}
              onChange={(e) => setSeats(e.target.value)}
            />
          </label>
          <label>
            Currency
            <select
              value={currency}
              onChange={(e) => setCurrency(e.target.value as typeof currency)}
            >
              {['USD', 'EUR', 'GBP', 'INR'].map((unit) => (
                <option key={unit}>{unit}</option>
              ))}
            </select>
          </label>
          <label>
            Monthly seat price in minor units, such as cents
            <input
              inputMode="numeric"
              value={price}
              onChange={(e) => setPrice(e.target.value)}
            />
          </label>
          <button
            type="button"
            disabled={!valid}
            onClick={() => {
              if (
                valid &&
                confirm(
                  'Save an internal pro forma estimate for ' +
                    money(Number(seats) * Number(price), currency) +
                    '? Nothing will be charged.',
                )
              ) {
                submit({
                  action: 'create',
                  id: crypto.randomUUID(),
                  statement_id: document,
                  plan_name: name.trim(),
                  currency,
                  monthly_unit_minor: Number(price),
                  seats: Number(seats),
                  consent: true,
                });
                setDocument('');
              }
            }}
          >
            Save estimate
          </button>
        </fieldset>
      )}
      {report.quotes.map((row) => (
        <article key={row.id}>
          <h4>
            {row.plan_name} ·{' '}
            {report.documents.find((doc) => doc.id === row.statement_id)
              ?.month ?? row.statement_id}
          </h4>
          <p>
            {row.seats} × {money(row.monthly_unit_minor, row.currency)} ·
            Estimate {money(row.estimate_minor, row.currency)} · No amount due
          </p>
          <a
            download={'pro-forma-' + row.id + '.json'}
            href={
              'data:application/json,' +
              encodeURIComponent(JSON.stringify(row, null, 2))
            }
          >
            Download pro forma
          </a>
          {row.voided_at ? (
            <p>Voided {new Date(row.voided_at).toLocaleString()}</p>
          ) : (
            report.can_edit && (
              <button
                type="button"
                disabled={busy}
                onClick={() => {
                  if (confirm('Void this estimate and retain the history?'))
                    submit({ action: 'void', id: row.id, consent: true });
                }}
              >
                Void estimate
              </button>
            )
          )}
        </article>
      ))}
    </details>
  );
}

function RoleAdmission({ workspaceId }: { workspaceId: string }) {
  const [report, setReport] = useState<RoleReport | null>(null);
  const [rules, setRules] = useState<RoleReport['restrictions']>([]);
  const [notice, setNotice] = useState('');
  const [busy, setBusy] = useState(false);
  async function load(edit = false) {
    if (busy) return;
    if (
      edit &&
      (!report?.can_edit ||
        !confirm(
          'Apply the checked restrictions to all new durable jobs for these roles?',
        ))
    )
      return;
    setBusy(true);
    setNotice('');
    try {
      const response = await fetch('/api/ai/execution-policy', {
        method: 'POST',
        cache: 'no-store',
        redirect: 'error',
        headers: { 'Content-Type': 'application/json' },
        signal: AbortSignal.timeout(17000),
        body: JSON.stringify({
          scope: 'roles',
          workspace_id: workspaceId,
          ...(edit ? { revision: report?.revision, restrictions: rules } : {}),
        }),
      });
      if (!response.ok) throw Error();
      const value = roleReport.parse((await response.json()).data);
      setRules(value.restrictions);
      setReport(value);
      setNotice(
        edit ? 'Updated job restrictions.' : 'Loaded current restrictions.',
      );
    } catch {
      setReport(null);
      setNotice(
        'Policy unavailable or update unconfirmed. Refresh before editing.',
      );
    } finally {
      setBusy(false);
    }
  }
  return (
    <details>
      <summary>Durable job restrictions by workspace role</summary>
      <p>
        Checked boxes block new jobs, including scheduled jobs. Existing jobs
        and direct, unsaved calls are unaffected. Unchecking removes this
        restriction only. All other permissions and quotas still apply.
      </p>
      <button type="button" disabled={busy} onClick={() => void load()}>
        Refresh restrictions
      </button>
      <p role="status">{notice}</p>
      {report && (
        <>
          <table>
            <caption>Blocked work · revision {report.revision}</caption>
            <thead>
              <tr>
                <th scope="col">Job</th>
                {governedRoles.map((role) => (
                  <th scope="col" key={role}>
                    {role}
                  </th>
                ))}
              </tr>
            </thead>
            <tbody>
              {jobKinds.map((kind) => (
                <tr key={kind}>
                  <th scope="row">{kind.replaceAll('_', ' ')}</th>
                  {governedRoles.map((role) => (
                    <td key={role}>
                      <input
                        type="checkbox"
                        aria-label={'Block ' + kind + ' for ' + role}
                        disabled={!report.can_edit || busy}
                        checked={rules.some(
                          (rule) => rule.role === role && rule.kind === kind,
                        )}
                        onChange={(e) =>
                          setRules(
                            e.target.checked
                              ? [...rules, { role, kind }]
                              : rules.filter(
                                  (rule) =>
                                    rule.role !== role || rule.kind !== kind,
                                ),
                          )
                        }
                      />
                    </td>
                  ))}
                </tr>
              ))}
            </tbody>
          </table>
          {report.can_edit && (
            <button
              type="button"
              disabled={busy}
              onClick={() => void load(true)}
            >
              Apply restrictions
            </button>
          )}
          {report.history.map((change) => (
            <details key={change.revision}>
              <summary>
                v{change.revision} · {change.changed_at} ·{' '}
                {change.changed_by ?? 'Former account'}
              </summary>
              <p>
                {change.restrictions
                  .map((rule) => rule.role + ' / ' + rule.kind)
                  .join(', ') || 'No additional restrictions'}
              </p>
            </details>
          ))}
        </>
      )}
    </details>
  );
}
