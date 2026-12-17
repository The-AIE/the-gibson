---
title: "13 · Adopting a project"
parent: The Doctrine
nav_order: 13
---

# 13 — Adoption: Pointing The Gibson at a Repo


> **Authority:** Non-normative. Explanation, rationale, and history only. Binding commit/PR/merge rules live in [`AGENTS.md`](../AGENTS.md). This file must not add, drop, or weaken those rules.

> 🙂 **In plain English:** Pointing this system at your project is itself a guided job:
> check how ready the project is, install the rule files and safety nets, then run a
> small practice task before trusting the full crew.

Adoption is itself an agent task with a playbook
([playbooks/adopt.md](../playbooks/adopt.md) — audit checklist inline). Fast path:
[QUICKSTART.md](../QUICKSTART.md). Target:
any repo, optimized for TypeScript/Next.js-on-Vercel, workable for anything with a
typecheck, a test runner, and a build.

Adoption is also where the fleet asks the user for the most: permissions, tokens,
settings changes, installs. **Every one of those asks follows the Ask Contract**
(AGENTS.md / doc 16): what I'm asking, what it does, why, and the risks — with
terminology explained inline and each step narrated. No bare commands, no
unexplained approvals, regardless of how technical the user seems.

## Step 1 — Harnessability audit (read-only)

Required sensor: `scripts/git-configure.sh --audit --repo owner/name --path <checkout>`
(issue #68). Reports live Git/GitHub/Vercel wiring vs Gibson contract. `--apply`
only mutates reversible settings (labels, `.gitignore` gibson/ state, squash +
delete-branch-on-merge). Protection / production-branch / DCO remain owner gates.


Score the repo's ambient affordances before promising autonomy:

- [ ] Typed language / strict mode on
- [ ] Deterministic gate exists (typecheck + lint + test + build all runnable)
- [ ] Clear module boundaries; hot files identifiable
- [ ] Hand-edited barrels/nav that should be generated (de-hot candidates)
- [ ] Test framework present; E2E possible (Playwright installable)
- [ ] CI present; branch protection on
- [ ] Vercel wiring: which branch is REALLY the Production Branch (verify in
      project settings, not docs); preview deployments on
- [ ] **Delivery control** ([docs/23](23-delivery-control.md)): run
      `scripts/delivery-control/audit.sh --repo owner/name` — fail or P0 the
      fix-list if the production write path is unprotected (`enforce_admins`,
      required reviews, strict checks, prod branch protection in model B)
- [ ] Schema/migration model (Prisma? migration files? who applies to prod?)
- [ ] Secrets hygiene (.env* ignored, no committed secrets — run gitleaks once)

Alongside the repo audit, run the **deployment audit** (doc 17 inspect mode) —
its baseline numbers become the budgets the UX-eval and drift sensors enforce.

Output: an adoption report with a harnessability grade and a fix-list. Low-grade
repos get affordance-improvement issues *first* — autonomy on an illegible codebase
is how you buy incidents.

## Step 2 — Install the contract (harness-neutral)

The target repo does **not** become a Gibson repo. It publishes an *autonomous
development contract* — the facts a machine needs to work here safely — and The
Gibson is one of several harnesses that can read it. A bare Claude Code session,
a Codex run, or a harness that does not exist yet gets the same affordances. The
coupling points one way: Gibson knows about the repo, the repo knows nothing
about Gibson.

Why that way round: a target that names its harness rots the moment you change
harnesses, and it teaches every passing agent a vocabulary it has no way to look
up. Repo facts age with the repo; process doctrine ages with the harness. Keep
them in separate files owned by separate repos.

1. Add the *Autonomous development contract* section to the target's `AGENTS.md`
   from `templates/target-repo/AGENTS-section.md` — repo-specifics only: gate
   commands, ground rules, hot files, framework warnings (pinned-version
   gotchas), deploy truth, the human-only action list, commit conventions. No
   harness name, no vendor name, no link into this repo's doctrine.
2. Copy `templates/target-repo/gate.json` to the target's `.agents/gate.json` —
   the machine-readable twin of the gate commands. `scripts/gate.sh` and
   `scripts/gate-baseline.sh` read it (falling back to the legacy
   `.gibson-gate.json` for repos adopted before the split).
3. `CLAUDE.md` → `@AGENTS.md` if not already.
4. Give the repo a claim mechanism if it has none, and name it in the contract —
   a `docs/active-work.md` table, or open-PR-body claims for repos that already
   coordinate through GitHub. Whatever the repo already does wins.
5. Labels: `tier-a/b/c`, `agent-claimed`, `blocked`, `halt`. Prefix them only if
   the repo needs to distinguish fleets.

Gibson-side state (`gibson/loop-state.md`, `gibson/journal.md`, `gibson/HALT`)
is created by the loop at runtime and is the *harness's* footprint, not the
repo's contract. Gitignore it in the target unless the team wants the journal.

## Step 3 — Install enforcement

### Tooling readiness for new adoptions

Fill the template's `tooling` object before claiming a new repo adopted. All five
profiles are explicit: `javascript` (ESLint), `python` (for example Ruff), `shell`
(ShellCheck), `actions` (actionlint), and `formatting` (a formatter in check mode).
These compose for mixed repositories; ESLint and Ruff cover different languages.
Choose repository-appropriate tools, without changing existing async rules as a
side effect. A genuinely absent surface uses `{"not_applicable":"reason"}`;
detected tracked files prevent that exemption. An omitted profile is missing.
The template deliberately starts incomplete so copying a file is not proof.

An applicable profile has this shape (use the repo's actual exact version):

```json
{
  "command": ["ruff", "check", "{file}"],
  "version": {"command": ["ruff", "--version"], "expected": "ruff <exact-version>"},
  "config": ["pyproject.toml", "uv.lock"],
  "sources": ["src/", "tests/"],
  "controls": {
    "positive": ".agents/tooling-controls/valid.py",
    "negative": ".agents/tooling-controls/undefined-name.py",
    "exit": 1,
    "diagnostic": "F821"
  }
}
```

Commands are argument arrays, not shell expressions. `{file}` is one complete
argument. Controls must be distinct tracked files and exercise the same configured
tool: valid input exits zero; invalid input emits the expected diagnostic and exact
nonzero exit. A no-op command, unavailable tool, crash, timeout or unrelated config
error fails proof. Keep negative controls under `.agents/tooling-controls/` and
exclude them from normal product checks; choose commands that explicitly check
them (for example an intentional ignore override) and cannot silently skip them.
Source scope uses tracked files or directory prefixes ending in `/`, not globs;
it must cover detected files for that profile. Formatting is declared separately.

List custom configs, wrappers and other behavior inputs in `config`. Standard
lockfiles/config files, tracked command arguments, controls and observed exact
tool versions, executable bits and verifier/helper code are also fingerprinted.
This is a bounded input model: unlisted
transitive/global configuration is not proven; use `--refresh-tooling` after
environment changes, and keep tools/dependencies pinned in the repo.

```bash
# Inventory runs declared version commands; review untrusted commands first:
node <gibson>/scripts/gibson-verify.mjs doctor --repo <target> --tooling-only
# After committing the adoption/repair and ignoring .gibson-receipts/:
node <gibson>/scripts/gibson-verify.mjs prove --repo <target> --base origin/main --adoption
```

`prove --adoption` requires `mode: "required"`, all applicable profiles, real
control results and the existing full product gate at the exact adoption head.
Receipts remain in `.gibson-receipts/<HEAD>.json`; no second test runner is installed.
Later `check`/`prove` reuses successful tooling controls while their inputs match,
but runs the product gate for the current head. `gate.sh` checks this evidence too,
so bypassing doctor does not bypass a required contract. Trusted base-tip
required mode cannot be removed or downgraded from a branch. A fresh CI runner
without a receipt runs `prove`, rather than invoking the required-mode gate alone.
For another default branch, pass `--base origin/<branch>`; the built-in gate
receives that ref. Direct gate invocations use `--tooling-base origin/<branch>`;
custom gate wrappers must forward it themselves.

Legacy repositories without tooling, or with `mode: "audit"`, report gaps without
blocking. Opt-in is a reviewed config change. Bootstrap/repair can create missing
tooling, but cannot mark it verified until the adoption command passes. This covers
repos adopted through this procedure and the updated gate; it does not discover
every newly created GitHub repo, alter branch protection, or retrofit old installed
workflows. Calibrate the installed workflow to call the updated `prove` path and
retain all existing required checks. Configuration/scope inventory and tool
canaries are evidence about wiring; the current-head product gate is separate.

From `ci/` and `templates/target-repo/`:

1. `gibson-gate.yml` — the green gate in CI (generate/typecheck/lint/test/build +
   claim-isolation check). Rename it on the way in if the target should stay
   vendor-neutral in its Actions tab; nothing depends on the filename.
2. `security.yml` — layers 1–3 hard-fail wiring (gitleaks, Semgrep, audit/OSV);
   layer 4 route-inventory scaffold; ZAP baseline job against preview URL.
3. Playwright config + `tests/e2e/flows/` scaffold with preview-URL wiring.
4. Schema-guard workflow when a schema exists.
5. DCO check if the repo signs commits.
6. Optional `.gibson-delivery.json` from
   `templates/target-repo/gibson-delivery.json` (branch model + required check
   context names). Harden only with operator apply approval:
   `scripts/delivery-control/apply-branch-protection.sh --apply`.
6. `scripts/preview-url.sh` **and** `scripts/ux-surface.sh` — the UX and DAST
   jobs need both. Without the surface filter every PR is treated as
   UI-affecting; without the preview resolver a UI PR fails closed.

Copied `ci/*.yml` templates pin `actions/checkout` v7 and `actions/setup-node`
v7, which run on Node 24 and need a GitHub Actions runner **>= v2.329.0**.
GitHub-hosted runners already meet that floor. On GHES or an older self-hosted
runner, required jobs such as `gibson-gate` fail closed and block every PR.
The same floor is noted in each template header and in `ci/README.md`. After
a Gibson update that changes template stamps, re-copy the shipped `ci/*.yml`
files into `.github/workflows/` (or the drift check in
`scripts/gibson-template-drift.sh` will exit 1) and confirm the runner version
before the first required-check run.

### Preview access (do this at adoption, not at the first red gate)

UX eval, ZAP, and the posture probe all target the **preview deployment**. If the
preview is unreachable, those jobs now fail rather than skipping green — a missing
result is not a pass (L-012). Two settings decide whether they can reach it:

| Setting | Where | Why |
|---|---|---|
| `VERCEL_AUTOMATION_BYPASS_SECRET` | repo secret; value from Vercel → Project → Settings → Deployment Protection | Without it, every CI request to a protected preview gets a 401 login page, and any gate that "passes" against it is lying |
| `VERCEL_TRUSTED_PREVIEW_ORIGIN` | Exact HTTPS origin for the protected preview, supplied by the trusted CI caller | For per-PR deployments, the trusted deployer sets the repository Actions variable `VERCEL_PREVIEW_ORIGIN_<PR number>_<full head SHA>`. The stock templates pass through whatever value exists when the job starts. To pick up a value published later, add a repository secret `GIBSON_PREVIEW_VARIABLES_TOKEN`: a fine-grained personal access token with **Variables: read** on this repository only. Do not store a GitHub App installation token in this secret. It expires after one hour, and from then on every read fails and the run stops. A GitHub App fits only where the workflow mints a fresh installation token in each job, which the stock templates do not do. The default `GITHUB_TOKEN` cannot read variables, whatever `permissions:` says. The stock jobs run the resolver from the PR checkout with this token in its environment, so leave the secret unset where PR code is not trusted to hold a read-only variables token. With that secret set, the resolver re-reads the per-head variable from the Actions API on each pass of its wait until it finds a value. A failed read, other than "not found", holds that pass rather than falling back to the shared origin, and if reads keep failing the run stops with an error naming the token. GitHub also answers "not found" for a repository the token cannot see, so "not found" counts only when the same token can list this repository's variables. The per-head value can replace the shared origin only while the resolver is still polling. Once a run has accepted a deployment at the shared origin, a per-head value published afterwards applies only to a rerun. A value published between a pass's read and its acceptance is not seen either. Where only the per-head origin may be graded, do not configure a shared one. Without the secret, a protected run with no origin at job start stops at once. Two PRs that share a commit still get distinct variables. Prefer an immutable per-deployment origin. With a shared `VERCEL_TRUSTED_PREVIEW_ORIGIN`, the trusted deployer must keep that origin bound exclusively to that PR and head from resolution until all grading finishes. A branch or staging alias that can move during the run is unsuitable. If the variable appears while the resolver is still waiting, that same run uses it. If the run has already failed, rerun the evaluation while the PR head is still current. Give each Vercel project its own GitHub environment name. A deployment that is still in progress in the trusted deployment's environment, or that names no environment, holds grading until it finishes, because it may replace the trusted deployment. A finished deployment of another project does not. Keep this value independent of PR content, check links, and discovery output. Missing or mismatched origins stop the credential-bearing run. For public previews, configure the exact origin for a custom domain or publisher. Also configure the intended project’s exact origin whenever multiple Vercel projects deploy the same PR head. Without a configured origin, the resolver selects the first eligible direct preview published by the Vercel GitHub App for that head, which can send grading to a different project. |
| Preview deployments enabled for PRs | Vercel project | No deployment, no target |

The trusted deployer owns cleanup. After a head is superseded or its PR closes, wait for its grading jobs to finish, then remove its variable. Old entries count toward GitHub’s [500 repository variables](https://docs.github.com/en/actions/reference/workflows-and-actions/variables#limits-for-configuration-variables) and can prevent registration of new previews. To rerun an evaluation for the current PR head after cleanup, first restore its PR-and-head variable from the trusted deployment record. Once the PR advances, the resolver rejects events for the superseded commit, even if its variable is restored. Run the evaluation for the new head instead. When that variable is absent, the templates use the shared origin if configured. Without either value, a protected run waits for the per-head variable only in CI with `GIBSON_PREVIEW_VARIABLES_TOKEN` set, and otherwise stops. It does not send credentials either way.

Upgrading: a repository that already has `VERCEL_AUTOMATION_BYPASS_SECRET` needs one of the two origins before it installs these templates. Without one, the UX, ZAP and posture jobs stop before any lookup with `an exact HTTPS VERCEL_TRUSTED_PREVIEW_ORIGIN from the trusted CI caller is required`. Nothing in the stock templates publishes the per-head variable. The trusted deployer has to.

**Which files count as user-visible** is a per-repo question. The defaults assume a
conventional `app/` `components/` `public/` layout; a repo shaped differently adds
`.gibson/ux-surface.conf` (one regex per line, `!` prefix for exceptions). Get this
wrong in the permissive direction and you have silently switched the UX gate off for
those paths — so verify with `scripts/ux-surface.sh --diff main` on a known UI PR
before trusting it.

Calibrate, don't transplant: budgets (Lighthouse, size) start at Gibson defaults and
get tuned to the repo's reality in the adoption PR.

## Step 4 — Baseline and burn-down

Run every gate once. Everything that fails becomes the **baseline** — recorded, not
hidden. File burn-down issues (report-only → hard-fail promotion schedule per gate,
doc 08). The gates go hard-fail on *new* regressions immediately; on the whole
codebase when the burn-down completes.

**A promotion to hard-fail is not done until the promoted path has run.** Static
sensors — a test that greps the workflow yaml, a baseline file that says the flow is
now required — go green whether or not the job ever executed. That is exactly how a
Playwright suite was promoted to hard-fail and merged while CI skipped it every
single run (L-011). Close a burn-down issue only when one of these is true, and say
which on the issue:

- one CI run executed the promoted path and was green (link the run), or
- an explicit, dated deferral is recorded with the local/prod evidence standing in
  for it.

`gibson-ux-eval` now annotates every run where the contract flows did not execute,
so "it looked green" stops being available as an answer.

## Step 5 — Wire the fleet

1. Register the repo in Agent Kontrol (project name, workdir on each machine).
2. Verify each intended runtime can: clone, run the gate, reach AK. One canary
   issue per runtime (a real but Tier A task) proves the loop end-to-end.
3. Seed `memory/`: adoption report becomes the repo's first DECISIONS entries.



## Dedicated reviewer identity (G14 setup — once per org)

Solo loops cannot satisfy GitHub branch-protection "required review" when the
builder and reviewer share one account (L-015 / L-021 / issue #67). Setup once:

1. Create a **machine user** or **GitHub App** with `pull-requests: write` on
   the target repo (no admin). Name it something like `gibson-reviewer`.
2. Store its PAT (or App installation token) as **`GH_REVIEWER_TOKEN`** in the
   *reviewer* shell only — never as the builder's `GH_TOKEN`.
3. Post formal reviews with:

   ```bash
   GH_REVIEWER_TOKEN=… ./scripts/formal-review.sh \
     --pr 42 --repo owner/name --event approve --body-file gibson/second-opinion.md
   ```

4. Or set `GIBSON_FORMAL_REVIEW=1` and pass `--pr` / `--repo` to
   `second-opinion.sh` so a `VERDICT: approve` becomes a formal review under the
   reviewer identity.

Tier C clears on the G12 floor (one independent approval at the exact head plus required checks, D-015), not on a formal review alone. Formal review unblocks Tier A/B mergeability;
it does not replace the remaining human gates.

## Definition of adopted

A Tier A issue can go plan→issue→build→test→review→eval→merge→deploy→verified with
**zero human touches**, and a Tier C issue clears on the G12 floor (one independent approval at the exact head plus required
checks, D-015) and stops only at the human gates that apply to it (for example G6
on billing code) and nowhere else.

## Reference adopter (as of 2026-10-21)

One real repository, read from its tree and settings on the date above, so the word "adopted" describes what was observed installed, not what was intended. It is described by role and deliberately not named here: the public tree does not name private deployments, and the maintainers hold the mapping from this profile to its repository. This page describes a positive example only; it does not publish the gaps or weaknesses of any specific deployment. Treat it as a dated observation, and re-read any target before quoting its state, because adoption moves weekly.

### A conference-management platform (production; payments and personal data)

**Gibson pieces installed:**

- Green gate twin: `.agents/gate.json`.
- Claim isolation: `scripts/check-active-work.mjs`, GitHub-native (the PR body's `- Active-work claim:` / `- Isolation:` lines are the claim), run in the repository's CI quality job.
- Review evidence: `scripts/pr-review-evidence.mjs`, a trust file under `.github/`, and a workflow publishing the `review-evidence` commit status. Same-actor rule on owner attestations; owner out of the loop since D-014.
- Merge captain: a workflow that squash-merges with `--match-head-commit` and refuses heads behind `main`. A risk-classifier workflow and a security-gate workflow.
- Branch protection on `main`: quality, build and end-to-end, DCO and `review-evidence` as required checks. DCO on every commit.
- Delivery control: a release role in its release doc; a dedicated production branch; production migrations only through a workflow that rehearses on a database branch and then applies; a promote script that is dry-run only by design.
- Independent reviewer: a dedicated reviewer App covers it (see the G14 setup above).

**Not installed, or different from the Gibson's templates:** no `.gibson-delivery.json` (required contexts come from branch protection); its own test-integrity sensors rather than the Gibson's `test-integrity.mjs`.

**Adoption state:** adopted in substance. Several Gibson gates were first proven here and generalized back. By its documented design, routine PRs land with zero human touches when the reviewer passes a head that contains the `main` tip; that behavior was not re-measured on 2026-10-21. The cost of the exact-head design is visible in one observed PR, which took over two hours from first push to a verdict, mostly in reviewer ticks and a discarded review.

---
[← 12 · Shipping to Vercel safely](12-vercel.md) · [Home](../index.md) · [14 · The sixteen interruptions →](14-human-gates.md) · [20 · Delivery control](23-delivery-control.md)
