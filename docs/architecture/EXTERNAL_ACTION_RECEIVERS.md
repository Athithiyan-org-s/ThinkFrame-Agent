# Fixed external action receivers (AAI-06)

This source extension reuses the artifact approval ledger, not the Rust pure-tool
sandbox or an agent-controlled HTTP client. Supported actions:

| Action                   | Fixed HTTPS POST path      | Reference receiver effect                               |
| ------------------------ | -------------------------- | ------------------------------------------------------- |
| deliver_artifact_v1      | /thinkframe/artifacts      | Existing artifact receiver protocol                     |
| create_work_item_v1      | /thinkframe/work-items     | Create one open work item with the approved saved text  |
| publish_review_notice_v1 | /thinkframe/review-notices | Publish one unread notice in the private receiver inbox |

No action is automatically enabled. No arbitrary URL, header, credentials,
recipient, command, callback or model-selected action is accepted. The new actions
require a retained succeeded local objective and task (answer for final output),
the exact saved artifact text, an operator-configured workspace/host/action
registration and distinct human approval and release. The old one-effect-per
artifact version and objective/task/host uniqueness is deliberately retained.

## Operator setup (separate from implementation)

After separately authorized migration and acceptance, configure the existing
private.artifact_destinations row and register one explicit row in
private.external_action_destinations with that same workspace/host, a listed
action, enabled=true and a finite expiry. Only the database operator may change
these private registrations. Updates rotate the registration revision and
invalidate unclaimed approvals. Do not configure through a browser or agent.
Drain old consumers and update core and clients together before enabling this
feature. No destination or login is created by migration 20261214022000.

The existing consumer uses its dedicated delivery login, pinned globally
routable IPv4, fixed TLS hostname, disabled redirects and separate mounted keys.
For Compose layer compose.external-actions.yaml over compose.artifact-delivery.yaml
and set THINKFRAME_DELIVERY_ACTION to exactly one supported additional action and
THINKFRAME_RECEIPT_KEY_PATH to a separate receipt verification key file.
The Terraform artifact_delivery object supports action and receipt_key_file.
Do not activate or deploy without owner approval. Legacy artifact delivery remains
the default and cannot claim rows for the new actions.

The optional reference receiver runs separately under an operator-controlled
identity, on its own restricted local volume behind TLS for the configured
hostname. It must NOT be mounted into the core API or given Supabase credentials.
Use the existing Python image/dependencies and run
`uvicorn external_action_receiver:create_app --factory --host 127.0.0.1 --port 8099 --no-access-log`
from apps/core-api on the receiver machine. The operator configures
THINKFRAME_RECEIVER_WORKSPACE, THINKFRAME_RECEIVER_HOST,
THINKFRAME_RECEIVER_ACTION, THINKFRAME_RECEIVER_DB (absolute private local SQLite
file), THINKFRAME_RECEIVER_REQUEST_KEY_FILE and
THINKFRAME_RECEIVER_RECEIPT_KEY_FILE. These are file-only, distinct high-entropy
secrets; never copy either into the browser or log the payload. Configure TLS
and the proxy to preserve the exact Host and only forward the fixed route.
The receiver creates a durable work_items or review_notices record in the
configured database, not a GitHub issue, email, or public notification.
The receiving system owns access, retention and removal of the content;
retain the minimal receipts/idempotency records independently so deletion of
a work item does not authorize a duplicate. The operator can integrate those
private records with their own work-item or inbox application.

## Wire and recovery

Body is the exact reviewed UTF-8 JSON containing studio and text. V3 HMAC input
is timestamp + "." + delivery UUID + "." + workspace UUID + "." + binding
digest + "." + action + "." + raw bytes. Header X-ThinkFrame-Action identifies
the fixed action. The action/config revision, saved revision, original objective
creation stamp, task, actor, workspace, destination, payload SHA-256 and expiry
are included in the database binding. The existing author/admin membership
and source are checked under locks before the one-use claim commits.

A receiver must commit the effect and immutable receipt in a single local
transaction and return the independently signed v1 receipt envelope. Only a
verified receipt matching the exact workspace, host, delivery ID, payload and
binding digest can confirm a new action. HTTP success by itself is insufficient.
The reference receiver stores the two types in separate tables with their own
initial states, under a unique delivery identity; conflicting duplicates fail.
On a lost response, the sender stays uncertain and does not replay.
The receiver operator may export the original evidence with
`python -m external_action_receiver --receipt <delivery-uuid>` and securely
transfer the envelope for the existing offline
`python -m artifact_dispatch --reconcile-receipt <file>` process.
No receipt authorizes resend, including not_applied. Existing artifact v1/v2
protocols and receipt evidence are preserved. External activation and runtime
acceptance are not part of this source delivery.
