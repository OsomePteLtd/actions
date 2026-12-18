# `e2e-gate-check`

Composite GitHub Action that gates a production deploy on the latest per-tag
e2e result published by `OsomePteLtd/e2e-testing`. The source of truth is a
single **result board** — `board.json` at the root of the orphan branch
`e2e-gate-board` on the e2e repo. After every e2e run on main, the producer
upserts its row into the board and force-pushes the lightweight tag
`e2e-latest` to the latest board commit. The gate reads the board at that
anchor and only passes when **both** conditions hold:

1. The board row `state` is `success`, **and**
2. The deploying SHA is an ancestor of the snapshot SHA captured at e2e-time
   for the caller service (i.e. the green e2e run actually covered the code
   being deployed).

This action is generic — it does not embed any service identifier, fixed list
of tags, or repository name in its logic. Every service-specific value is
passed as an input.

## Board shape

`board.json` is a flat object keyed by `<execution_tag>+#<service>` (one folded
row per registered service), `<execution_tag>+<domain_tag>` (per-domain rows),
and `<execution_tag>+umbrella` (the execution-scope catch-all):

```json
{
  "@e2e+#billy": {
    "state": "success",
    "passed": 42,
    "failed": 0,
    "domains": ["@subscription-management", "@billing-contracts"],
    "reds": [],
    "ranAt": "2026-06-12T08:10:00Z",
    "runUrl": "https://github.com/OsomePteLtd/e2e-testing/actions/runs/123",
    "versions": { "billy": "abc123def456" }
  },
  "@e2e+umbrella": { "...same shape..." }
}
```

- `state` is `success` or `failure` (the board never carries `pending`/`error`).
- `versions` values are 12-character short SHAs of each onboarded service at
  e2e-time. A service appears here only if it is onboarded in `GATE_SERVICES`
  on the e2e-testing side.

## Inputs

| Name                | Required | Default                   | Description                                                                                                                                                                  |
| ------------------- | -------- | ------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `execution_tag`     | yes      | —                         | Execution scope tag (e.g. `@e2e`). Combined with `#<service>` to form the primary board key `<execution_tag>+#<service>`. Also used for legacy fallbacks and `<execution_tag>+umbrella`. |
| `domain_tag`        | no       | `''` (empty)              | Optional legacy domain gate tag (e.g. `@billing`). Consulted only as a fallback when `<execution_tag>+#<service>` is not yet on the board; new callers can omit it. |
| `anchor_domain_tag` | no       | `''` (empty)              | Optional legacy anchor domain tag (PF-3139). Consulted after `domain_tag` only when `<execution_tag>+#<service>` is not yet on the board; new callers can omit it. |
| `service`           | yes      | —                         | Service key used to form the primary board key `<execution_tag>+#<service>` and look up the snapshot SHA at `versions.<service>` (e.g. `billy`).                             |
| `deploying_sha`     | yes      | —                         | SHA being deployed; typically `${{ github.sha }}`. Used as first arg to `git merge-base --is-ancestor`.                                                                      |
| `token`             | yes      | —                         | GitHub token with read access on `e2e_repo`.                                                                                                                                 |
| `e2e_repo`          | no       | `OsomePteLtd/e2e-testing` | Repository that owns the result board and anchor tag.                                                                                                                        |
| `anchor_ref`        | no       | `e2e-latest`              | Tag pointing at the latest board commit. The producer pushes a lightweight tag; annotated tags are tolerated and dereferenced. Unrelated to `anchor_domain_tag`.             |
| `gate_mode`         | no       | `block`                   | Enforcement mode: `block` (exits non-zero on gate failure), `report` (always exits 0, logs decision in `gate_decision` output and step summary), or `off` (skips all checks, exits 0). |

## Outputs

| Name            | Description                                                                                                  |
| --------------- | ------------------------------------------------------------------------------------------------------------ |
| `anchor_sha`    | Commit SHA on `e2e_repo` that `board.json` was read from (the board commit `anchor_ref` points to).          |
| `snapshot_sha`  | Snapshot SHA of the caller service captured at e2e-time, read from the selected board row at `versions.<service>`. |
| `tag_used`      | Tag identifier actually consulted: `#<service>` on the primary path, `domain_tag` or `anchor_domain_tag` on a legacy fallback path, or the literal `umbrella` on the umbrella path. |
| `gate_decision` | One of: `pass`, `fail-state`, `fail-stale`, `fail-missing`.                                                  |

All outputs are populated even on failure (via an `if: always()` final step), so
the calling workflow can branch on `gate_decision` while still failing the job.

## Decision table

| Decision       | Meaning                                                                                                                                                      |
| -------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `pass`         | Board row state is `success` and the deploying SHA is an ancestor of the snapshot SHA — the green e2e run covers this deploy.                                 |
| `fail-state`   | The selected board row has `state: failure` — the latest e2e run for this tag did not pass.                                                                   |
| `fail-stale`   | The row is green, but the deploying SHA is **not** an ancestor of the snapshot SHA — e2e has not yet run against code that includes this deploy.              |
| `fail-missing` | Something needed by the gate does not exist: the anchor tag, `board.json` at the anchor (or it is unparseable), every board key it tried (primary `#<service>`, legacy `domain_tag` and `anchor_domain_tag` if supplied, and `umbrella`), the service entry in `row.versions` (service not onboarded in `GATE_SERVICES`), or a SHA that cannot be resolved in the caller's checkout. |

## How to unblock a failing gate

- **`fail-state`**: Fix (or confirm flake on) the failing e2e run — the job
  summary links the run via the row's `runUrl` — then re-run e2e so the
  producer flips the row back to green.
- **`fail-stale`**: Re-run e2e so the board snapshot advances past your
  deploying commit.
- **`fail-missing` (no row for your keys)**: Ensure the service is registered
  in `e2e-testing`'s `.github/gate-services.json`, then re-run `e2e-dispatch`
  so the producer writes its `#<service>` row. The job summary lists every key
  that was tried, in the order they were tried.
- **`fail-missing` (no `versions.<service>` in the row)**: Onboard the service
  in `GATE_SERVICES` on the e2e-testing side, then re-run e2e.

In all cases the refresh command is:

```bash
gh workflow run e2e-dispatch.yml -R OsomePteLtd/e2e-testing
```

## Minimal caller example

The caller is responsible for checking out its own repository with full
history (`fetch-depth: 0`) so the ancestor check can resolve both the
deploying SHA and the 12-char short snapshot SHA locally.

```yaml
jobs:
  e2e-gate:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
        with:
          fetch-depth: 0

      - name: e2e gate
        id: gate
        uses: OsomePteLtd/actions/packages/e2e-gate-check@master
        with:
          execution_tag: '@e2e'
          service: billy
          deploying_sha: ${{ github.sha }}
          token: ${{ secrets.OSOME_BOT_TOKEN }}
```

## Behavior

- **Row lookup**: The primary board key is always
  `<execution_tag>+#<service>` (e.g. `@e2e+#billy`), because `e2e-testing`
  owns tag selection in `.github/gate-services.json` and folds a `#<service>`
  row for every registered service. If absent, the gate tries
  `<execution_tag>+<domain_tag>` (when `domain_tag` was supplied and differs
  from `#<service>`), then `<execution_tag>+<anchor_domain_tag>` (when
  supplied), then `<execution_tag>+umbrella`. If none of them exists,
  `gate_decision=fail-missing` and the action exits non-zero. The job summary
  lists every attempted key.
- **Stale snapshot (ancestor semantics)**: The action runs
  `git merge-base --is-ancestor <deploying_sha> <snapshot_sha>` in the
  caller's checkout.
  - `deploying_sha` is the **first** argument (potential ancestor).
  - `snapshot_sha` is the **second** argument (potential descendant).
  - Exit `0` → the deploying SHA is an ancestor of the snapshot SHA, so the
    green e2e run covers the deploy. **PASS.**
  - Exit `1` → the snapshot predates the deploying SHA, so the green row does
    not cover what is being deployed. `gate_decision=fail-stale`.
  - Exit `>1` → a SHA could not be resolved locally (e.g. the short snapshot
    SHA is unknown because the checkout is shallow).
    `gate_decision=fail-missing`, with a hint to use `fetch-depth: 0`.
  The argument order is critical: inverting it would let stale snapshots pass
  while blocking fresh deploys.
- <a id="anchor-domain-fallback"></a>**Legacy `domain_tag` / `anchor_domain_tag` fallback**:
  Existing callers that still pass `domain_tag` (e.g. `@billing` or `#core`)
  and/or `anchor_domain_tag` continue to work without edits: `<execution_tag>+#<service>`
  is always checked first, and the legacy inputs are only consulted if the
  folded service row is not on the board yet. New callers only need `service`
  and `execution_tag`.

  ```text
  new caller:    service: billy   (no domain_tag / anchor_domain_tag)
    keys tried:  @e2e+#billy -> @e2e+umbrella

  legacy scalar: service: billy   domain_tag: '@billing'
    keys tried:  @e2e+#billy -> @e2e+@billing -> @e2e+umbrella

  legacy multi:  service: core    domain_tag: '#core'   anchor_domain_tag: '@core'
    keys tried:  @e2e+#core -> @e2e+@core -> @e2e+umbrella
  ```
- **`e2e-latest` anchor rationale**: The lightweight tag `e2e-latest` is
  force-pushed by the e2e-testing producer to the latest board commit after
  every e2e run on main, so the gate always reads a single, consistent
  `board.json` in two API calls (resolve tag, fetch file) regardless of how
  many tags or services exist.

## Operational note (E6 freeze trade-off)

There is no time-based freshness check (no `max_age_hours`, no timestamp
comparison). The gate is purely SHA-based: if the snapshot covers the
deploying SHA and the row is green, the deploy proceeds regardless of when
e2e last ran. The row's `ranAt` is surfaced in the job summary for humans, but
it is never part of the decision.

The trade-off is **E6 (freeze windows)**: during a stage-deploy freeze, the
scheduled e2e run will not advance the board, so production deploys for
commits made *after* the freeze began will fail with `fail-stale` until an
on-demand e2e run is triggered manually:

```bash
gh workflow run e2e-dispatch.yml -R OsomePteLtd/e2e-testing
```

This is the intended behavior: deploys never bypass e2e by virtue of "the
last run was recent enough" — they always require a snapshot that includes
the deploying commit.

## What's NOT in this action

- **No commit statuses.** v1 read per-tag GitHub commit statuses; the producer
  no longer emits them. The board file is the only source of truth.
- **No retry logic.** The board is fetched once. If an API call fails
  transiently the gate fails closed; re-run the workflow to retry.
- **No time-based freshness.** Freshness is enforced structurally via the
  ancestor check, not via wall-clock age of the board row.
- **No test execution.** The action only *reads* the board produced by the
  e2e-testing repo. It never runs Playwright, never installs dependencies,
  and never touches the calling service's test suite.
- **No git mutations.** The action performs no `git add`, `git commit`, or
  `git push`. The ancestor check only reads the local object database of the
  caller's checkout.
- **No third-party actions.** All work is done in pure bash composite steps,
  using `gh`, `jq`, and `git` already provisioned on the runner.
