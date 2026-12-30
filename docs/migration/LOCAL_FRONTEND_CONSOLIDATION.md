# Local infrastructure frontend consolidation

Date: 2026-12-15. Source implementation only; no Terraform initialization, plan,
apply, image build, service startup, browser validation or deployment occurred.

## Authoritative frontend selection

The existing local Terraform module now selects the same official Next.js
application as the approved launcher and Compose architecture. `enable_browser`
defaults true and requires the independently approved immutable `images.browser`.
Python Core remains the authoritative domain and intelligence API on loopback8000.
The Next BFF uses that fixed origin, its current caller session and public
Supabase configuration. It receives no privileged worker or provider credential.

The retained Python UI is explicitly opt-in through `enable_python_web_compat`,
false by default. It requires its own `images.web` and remains on loopback8010.
Disabling Next creates a headless profile unless compatibility was independently
selected. Existing Terraform resource keys remain unchanged: `browser` is Next
and `web` is Python compatibility. No old image is silently reinterpreted and no
state migration is generated.

The Next standalone listener stays on loopback3010 with its dedicated bounded
cache tmpfs. Existing optional TLS routes the configured loopback9443 origin to
that listener; the public image variables and Supabase redirects must match.
The default service state remains stopped. Old configurations lacking the
approved Next image fail the source precondition, requiring an explicit owner
choice before a later authorized apply. Operators retaining an existing Python
container must explicitly select compatibility before that later plan.

## Related account and capability wiring

The official application receives existing read, local inference, workflow,
workspace write, invitation, media, speech and managed-training feature flags.
Python Core generates local invitation preview links against the selected Next
origin; explicit compatibility supplies the origin only when Next is disabled.
A headless profile cannot enable invitation preview without a frontend.
Execution, private context transfer, model activation and external effects still
require their existing independent backend contracts.

`preview.web` and `browser_origin` return the official application or null.
`preview.python_compatibility` and `python_compatibility_origin` distinguish the
explicit retained surface. Both example environment files select Next and do
not supply an unsolicited Python image.

## Source inventory and continuation

- `infra/terraform/local/frontend.tf`: explicit frontend selection and environments.
- `main.tf`: selected services, invitation origin/precondition and accurate output.
- `speech.tf`: speech remains independent of frontend choice.
- `variables.tf` and development/staging examples: approved-image requirements.
- `README.md`: retained resource identities and later plan handoff.

The preceding invoice023 unit was confirmed by fresh Git fetch at remote
`c8acc7b64c1bb8514710422e0de757bf18afd92c`, source tree
`7f5f5dc3e0cebbba9540205d682382eb9abb47ba`, identical to preserved local checkpoint
`c74fe380301d66f80b1815e6af09b7270dd4e146`. This frontend source unit adds no
migration. Knowledge lifecycle024, semantic artifact attestation025 and encrypted
backup/recovery source remain independent continuation units.

Source implemented: this infrastructure frontend alignment. Source incomplete:
remaining phase/AAI/technology requirements under source reconciliation. Runtime
acceptance, external dependency configuration, activation and deployment remain
separate pending statuses. Existing safeguards and automated CI are unchanged.


## Local TLS invitation origin follow-up

The preview delivery gate accepts the approved HTTPS loopback edge, including
one explicitly configured subdomain of localhost, while still requiring a
loopback HTTP Supabase project. This keeps manual invitation links at the
official configured origin when the optional TLS edge is selected. Hosted
database preview remains refused; required real email delivery still needs
its existing independent HTTPS configuration and sender credential.
No invitation was issued or sent by this source change.
