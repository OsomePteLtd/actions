# Backend CI

```
changes -> setup -> checks + diff-check + workflow-lint + terraform-lint -> tests (N) -> coverage -> deploy-trigger
                                                                         ci-status (always, only required check)
```

| Layer | Owns |
|---|---|
| `.github/workflows/backend.yml` | order, needs/if, path rules, services, shard matrix, permissions, timeouts, runners |
| `ci/<stage>/action.yml` | the steps of one stage |
| caller (`examples/*.yml`) | inputs + explicit secrets only |

## Path rules (inside the skeleton, not trigger `paths:`)
| Change on PR | Runs | Skipped (= success in CI status) |
|---|---|---|
| code (or any file matching no group) | changes, setup, checks, diff-check, tests×N, coverage, deploy-trigger | — |
| infra only | changes, setup, lint job → linter.yml terraform (auto-skips if no `.tf`) | checks, tests, coverage |
| workflows only | changes, setup, checks (light: no tests), lint job → linter.yml (actionlint + SHA pins) | tests, coverage, diff-check |
| docs only | changes, setup | everything heavy |
| mixed | union of the rows above | — |
| push / tag / dispatch / merge_group | full (all groups true) | — |

`CI status` (always runs): fails on any `failure`/`cancelled`; `skipped` passes, **except** a gate the rules required (code→checks+tests, workflows→checks+lint, infra→lint), which must be `success`. `changes` and `setup` must always succeed.
Default globs (override via `code_globs`, `infra_globs`, `workflows_globs`, `docs_globs`):
- code: `src/** db/** bin/** test/** tests/** package.json package-lock.json .npmrc .nvmrc tsconfig* jest* serverless* *.serverless.ts webpack* migrations.js secrets.json .sequelizerc .eslintrc* .prettierrc* .depcheckrc .cspell.json knip* i18next* eslint-plugin-*/** docker-compose.yml`
- infra: `terraform/** infra/** **/*.tf **/*.tfvars **/.tflint.hcl`
- workflows: `.github/**`
- docs: `**/*.md docs/**`
Unmatched file ⇒ code (fail safe). `src/x.md` matches docs + code ⇒ code.

Draft packages: when `package-lock.json` resolves a prerelease `@osome/*` or `@osomepteltd/*` version (a draft SDK under test), `checks` builds the bundle with `NPM_CONFIG_LEGACY_PEER_DEPS=true`. serverless-webpack's nested `npm install` ignores `package.json` overrides, so the draft would fail the libraries' sdk peer ranges. Other builds are unchanged.

CD: `deploy-backend.yml`, queued per env (`cancel-in-progress: false`), never cancels.
CI-only callers (npm packages such as the SDKs) pass `deploy: false`: deploy-trigger never runs, so no deployment record is created on any event, even for a PR with a `deployed to stage` / `deployed to test-N` label. Default `true` keeps today's behaviour.
Use: copy `examples/shiva.yml`. Required: `ci_role_arn` (variable, no default), `static_scripts`, 4 secrets.
Extra checkout (off by default): `extra_checkout_repo: OsomePteLtd/pablo`, `extra_checkout_ref`, `extra_checkout_path` (a new workspace subdirectory: it must not exist yet and no component may be a symlink, checked by `ci/tests/extra-checkout-guard.sh` before checkout) and secret `EXTRA_CHECKOUT_TOKEN` check out a second repo in each test shard, with `persist-credentials: false`. `extra_pre_test_scripts` then runs `npm ci` and those npm scripts inside it (e.g. its migrations into the shared Postgres), before `pre_test_scripts` and `migrate_script`. That repo's install and scripts run with the job's AWS role and registry tokens, so only point it at a repo of ours.
Caller job grants `contents: read, id-token: write, pull-requests: read`. Required check: `ci / CI status`.
Versioning: callers use `@master` (no release tags for now), so every merge to master reaches all callers on their next run. Rollback: revert the change on master, or pin the caller to a known-good commit SHA.
