# GitHub Actions environments

ThinkFrame reserves three GitHub Actions environments:

| Environment   | Intended use                                              | Recommended deployment branch policy |
| ------------- | --------------------------------------------------------- | ------------------------------------ |
| `development` | Development-only integrations and preview deployment work | `Develop`, `feat/**`, `fix/**`       |
| `staging`     | Controlled pre-production acceptance                      | `Develop`, `release/**`              |
| `production`  | Production deployment only, when separately approved      | `main` only                          |

These are deployment boundaries, not substitutes for pull-request review or
repository branch protection. The current repository has no application
deployment workflow, so no environment is currently used to deploy the app.

## Create the environment records

After this setup is merged into the repository's default branch:

1. Open **Actions → Bootstrap GitHub Environments**.
2. Select **Run workflow** on the default branch.
3. Enter exactly `CREATE_ENVIRONMENTS` in the confirmation field.
4. Run the workflow and wait for its three environment-registration jobs.

The workflow references `development`, `staging`, and `production` with
`deployment: false`. It does not check out source, request a GitHub token,
read secrets, deploy code, access Supabase, or create deployment records.
It only causes GitHub to register any missing environment names.

GitHub automatically creates an environment when a workflow references a
name that does not exist. A newly created environment has **no protection
rules and no secrets**. The bootstrap workflow cannot configure reviewers,
branch restrictions, wait timers, or secrets. A repository administrator
must configure those settings in **Settings → Environments** before any
deployment workflow uses an environment.

If an environment already exists, the workflow does not change its settings.

## Configure protection rules

Open [repository environments](https://github.com/Athithiyan-org-s/ThinkFrame-Agent/settings/environments)
and configure each environment:

### development

- Restrict deployment branches to `Develop`, `feat/**`, and `fix/**`.
- Required reviewers are not necessary for development-only previews.
- Do not add production credentials.

### staging

- Restrict deployment branches to `Develop` and `release/**`.
- Require an authorized reviewer before a deployment.
- Use only staging-scoped credentials if a future approved deployment
  workflow actually requires them.

### production

- Restrict deployment branches to `main` only.
- Require one or more authorized reviewers.
- Enable **Prevent self-review** where available.
- Keep production secrets out of development and staging.
- Do not add secrets until an approved production workflow consumes them.

Choose reviewers who are authorized and available to approve deployments.
Environment approvals do not replace code review, required status checks,
or repository branch protection.

## Secrets and variables

No environment secrets or variables are currently required. The existing
CI workflows use disposable local Supabase credentials and do not need
hosted Supabase, Gemini, Resend, or production values.

When an approved deployment workflow is introduced:

1. Document the exact variable and secret names it consumes.
2. Add non-sensitive configuration as environment variables.
3. Add credentials as environment secrets through the GitHub Settings UI.
4. Scope each secret to the single environment and service that needs it.
5. Never put secret values in workflow YAML, repository files, logs,
   pull-request comments, or `.env.example`.

For Codespaces credentials, use the separate Codespaces secret settings;
Actions environment secrets are not automatically Codespaces secrets.

## Official references

- [Managing environments for deployment](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments)
- [Using an environment in a workflow](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/deploy-to-environment)
- [Codespaces development containers](https://docs.github.com/en/codespaces/setting-up-your-project-for-codespaces/configuring-dev-containers)
