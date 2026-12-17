---
title: "Changelog"
nav_exclude: true
---

# Changelog

Written for fork owners deciding whether to take an update: what changed, why,
and any migration note. Sync PRs (docs/18) quote the relevant entries verbatim.

## Unreleased

### review-evidence: register the `claude` and `codex` GitHub author logins
`config/review-evidence.v1.json` now lists the GitHub user logins `claude` and `codex` with vendors `claude` and `codex` and role `author` only (the same author-only, no-app shape as the #779 `dependabot[bot]` and #459 `dmessing` entries; Mark authorized, 2026-12-06). These are the CLI/API author logins that appear on commits in Gibson #762 and #769, not the lane-bot or `chatgpt-codex-connector[bot]` App identities. Before, any head that included those logins failed closed as `identity-unresolved` before a reviewer could be considered.

A GitHub-signed (`verified`) commit under either login now resolves to that vendor. An unverified commit under those logins still needs an owner attestation at the exact head (`author-vendor:`), the same rule as any other listed non-lane-bot, non-human, non-owner login — that is the #769 Codex-commit shape. Vendor `claude`/`codex` (not `human`) keeps same-vendor exclusion, so a Claude or Codex reviewer cannot clear a head that includes that vendor. The entries grant no reviewer role, no `appSlug`/`appId` and no attestation vendor. Look-alike logins stay unresolved. A trailerless owner commit on the same head still needs the independent reviewer. Forks that take this update gain the same behaviour; remove the entries to keep those logins unresolved.

### ci/ templates: checkout v7.0.1 and setup-node v7.2.0 (#768)

- **What changed:** The five shipped `ci/` workflow templates now pin `actions/checkout` v7.0.1 (`3d3c42e5…`) and `actions/setup-node` v7.2.0 (`8fccf151…`), matching the SHA-plus-version-comment style already used in this repository. Checkouts that do not need persisted git credentials set `persist-credentials: false`. `ci/schema-guard.yml` still fetches missing base/head SHAs on private repos, but does so with a one-shot auth header (same pattern as `ci/gibson-gate.yml`) rather than leaving `GITHUB_TOKEN` in `.git/config`. Template headers, `ci/README.md` and `docs/13-adoption.md` state the runner floor: GitHub Actions runner **>= v2.329.0**.
- **Why:** Dependabot only scans `.github/workflows/`, so adopter copies of `ci/` had stayed on checkout v4.2.2 (three majors behind). checkout v7 is a Node 24 runtime, moves credentials to a runner temp file, and blocks some fork-PR flows for `pull_request_target` / `workflow_run` (these templates stay on `pull_request` / `schedule` / `workflow_dispatch`).
- **Migration:** Re-copy the five `ci/*.yml` templates into the adopter's `.github/workflows/` after updating The Gibson. Until you do, `scripts/gibson-template-drift.sh` exits 1 on stamp/content drift. Confirm self-hosted or GHES runners are at least v2.329.0 before the next required-check run. `actions/upload-artifact` in these templates remains on v4.6.2 for a follow-up bump.

### review-evidence: register `dependabot[bot]` as a human author identity
`config/review-evidence.v1.json` now lists `dependabot[bot]` with vendor `human` and role `author` only (the same shape as the #459 `dmessing` entry; Mark approved, 2026-12-05). Before, any Dependabot head failed closed as `identity-unresolved` before a reviewer could be considered, so no Dependabot PR could ever clear `review-evidence`. Vendor `human` excludes no reviewer, so a Dependabot head still needs an independent approval at the exact head plus the required checks; the entry grants no reviewer role, no `appSlug`/`appId` and no attestation vendor. Look-alike logins stay unresolved and a trailerless owner commit on the same head still needs the independent reviewer. Forks that take this update gain the same behaviour; remove the entry to keep Dependabot unresolved.

### Reviewer findings: a `pre-existing` kind so old bugs are not charged to the author
`config/review-finding-classes.v1.json` gains kind `pre-existing` (`blocking: false`): a defect that already exists on the base revision and that no changed line reaches or makes worse. It must carry a `trigger:` line like a blocker and a `base:` line whose evidence is a `path:line` or a commit SHA (`base: n/a` is rejected). A `path:line` needs no file extension: `LICENSE:12` and `Dockerfile:10` count, and a lowercase extensionless file is written `./name:line`, because a lowercase bare word such as `line:12` stays prose. The requirable fields, and the wording used when one is missing, live in that file's `fields` object; `scripts/review-findings-lint.mjs` builds its field parser from those keys. A defect the diff reaches stays a blocker. `playbooks/reviewer.md` and `docs/review-protocol.md` say when to record the kind and do not make it an exception to that rule. The linter checks the lines and the `base:` shape. Whether the diff reaches the defect stays reviewer judgment. A malformed vocabulary (a `requires` list that is not an array of unique strings, an unknown field, a non-boolean `blocking`, a kind or class key that is not lowercase, a missing `fields`, `kinds` or `classes`, a `defaultKind` that is not a known lowercase kind, a blocking kind that does not list `trigger`) exits 2. That check runs once, inside `lint()`, and an imported `lint()` throws. Nested-bullet field lines are read. The first non-empty value for a lowercase field name is kept, so a later prose sub-bullet does not replace it. A finding's parsed fields hold own keys only, so a required field named `constructor` is reported when its line is missing. Report-only, as the rest of the findings vocabulary.

### Docs and messages: retire the remaining Tier C human merge-gate wording (D-015; #597, #598, #611)
Combines #597 and #598 with one completing pass. D-015 already decided that a Tier C change clears on one independent approval bound to the exact head plus the repository's required checks, with no owner merge step based on Tier C alone; AGENTS.md, docs/06, docs/14, the release playbook and the policy manifest already said so on main. Updated: the README pipeline diagram, FAQ, HOW-IT-WORKS (stop list, solo model, independence, risk tiers, security stage), docs/11 (reviewer handoff, merge step, digest queue, per-tier contract), docs/13, docs/29, fleet-review-conventions (the required-check call is G14, not G12), the loop-step reviewer and release hats, the token-efficiency Tier C scenario, GUIDE (owner role, release example, quick reference), the decision-card template (its owner example is now a G6 billing decision), the gibson and gibson-setup skills, the `tier-c` label description, and release-preflight's help and Tier C blocker message with its test substring. An adopted repository's existing `tier-c` label keeps its old description (`git-configure.sh` only sets a description when it creates a label); update it by hand with `gh label edit tier-c --description ...` if wanted. Wording follows the one-independent-reviewer contract adopted in #623: the reviewer must be independent of the author; cross-vendor is preferred, not required. Preserved: G6 (billing/pricing/payment merge gate), G4, G1 and the one-schema-merge-in-flight rule, every other owner gate and explicit hold, adversarial review, serialization of stateful changes, delivery control's audit → dry-run → human apply, and the ratchet's owner sign-off. release-preflight still downgrades a Tier C admin candidate to BLOCKED (exit 1) and clears its admin reasons; no gate, tier, trust or sensor logic changed.

### pr-size: document-only PRs are exempt from the size budgets
`config/pr-size.v1.json` sets `docsOnlyExempt: true` (owner sign-off: Mark, 2026-10-26). A PR whose every file path matches the configured docs patterns, binary attachments under docs paths included, no longer fails `pr-size` for being large. A rename qualifies only when both its source and destination are docs paths, so moving code into `docs/` voids it, as does any other non-docs file. Eligibility is by docs-pattern membership in the trusted base config (a `docs/diagram.svg` still counts as generated, but is still a document), and an empty diff does not qualify. Product and mixed PRs are unchanged.

### Docs: `docs/32-plain-english.md` — a five-minute layperson overview

- **What changed:** New `docs/32-plain-english.md` explains the Gibson as a governance harness (the idea, the assembly line, terms of art, the rules that matter most, where adoption stands). The README, docs index and glossary link to it; the glossary gains Coordinator and Lane bot.
- **Why:** HOW-IT-WORKS.md is comprehensive but long; first-time readers needed a short on-ramp that explains the jargon.
- **Migration:** None. Non-normative; no rule, gate, tier or sensor changed.

### Docs: Mission Control is now Agent Kontrol; new doc 31 explains how the two work together

- **What changed:** Every reference to Mission Control (and its "MC" abbreviation) in the README, FAQ, guides, adapters, playbooks, `docs/` and script help text now says Agent Kontrol (AK). `docs/31-agent-kontrol.md` is new: the law/manager split, each hand-off point and which side is authoritative, role mapping, setup, and what the pairing deliberately does not do. The glossary, docs index, README and FAQ link to it. `docs/09` no longer says the runtime store is Supabase (Agent Kontrol uses Postgres).
- **Why:** The Gibson now runs with Agent Kontrol as its fleet manager, and the old name sent readers to a retired repo.
- **Migration:** None. Agent Kontrol kept the `MC_URL`/`MC_TOKEN` environment variables, `~/.mission-control/` and the dispatcher's launchd label, so no configuration changes. `memory/` ledgers keep the old name as a historical record. No rule, gate, tier or sensor changed.

### Undeclared lanes and `--no-verify` commits are caught before review time (follow-up to #523)

- **What changed:** `scripts/loop.sh` walks the handed-off range for commits `review-evidence`
  would report `identity-unresolved`: author or committer email that does not provably map to a
  GitHub login (a noreply address carries its login; any other address is proven only through
  GitHub's commit search by email in the repository — only a plain address shape is ever sent, and a hit counts only when the returned commit carries exactly that email — else `login-unresolved`), a login not listed
  as an author in `config/review-evidence.v1.json` at the trusted base ref (never the lane's own
  copy; a governed target repository with no table falls back to the harness's own
  `config/review-evidence.v1.json`; no readable table, nothing resolves), a listed identity outside its `authorCommits`
  allowlist, and, for an owner identity, no `Agent-Vendor:`
  trailer, more than one vendor, an unknown vendor, or a `.invalid` author/committer email — and
  blocks the supervisor handoff naming the SHAs and the fix, beside the existing Signed-off-by
  walk. `scripts/prepush.sh` reports the same walk over `origin/main..HEAD` (`agent-vendor`
  probe: FAIL on a declared lane, WARN/report-only on an undeclared checkout). The rule is one
  function in `scripts/lib/agent-vendor.sh`. `scripts/setup-hooks.sh --vendor from-reservation`
  declares a lane from its own `claim.sh` reservation commit (the one whose `Gibson-Branch:`
  names the checked-out branch, so a stacked lane never inherits its parent's vendor) and
  refuses when none names this branch, more than one does, it has no trailer, or its trailers
  disagree. `scripts/claims-status.sh` prints an "undeclared
  lanes" list after the claim table: every registered worktree on a lane branch with no
  `gibson.agentVendor`, each with the fix. Sensors: `dco-handoff.test.sh`, `prepush.test.sh`,
  `setup-hooks.test.sh`, `claims-status.test.sh`; `loop-handoff.test.sh` fixtures now commit as a
  resolvable lane identity with one trailer, as a real lane does.
- **Why:** the hooks from #523 run only on a declared lane, and `git commit --no-verify` skips
  them on any lane. Lanes created before #523 are undeclared, so their commits still reach
  review-evidence with no trailer and fail there — the last place to learn it. The loop and the
  pre-push check are the first.
- **Migration note for forks:** nothing to install. Inside each existing lane worktree run
  `scripts/setup-hooks.sh --vendor from-reservation` (or `--vendor <name>` for a hand-made lane);
  `scripts/claims-status.sh` shows which lanes still need it. A lane handoff whose range has an
  unvendored commit is now blocked by the loop until the commit is amended or rebased.

### Lane commits carry `Agent-Vendor:` at commit time (the 2026-10-21 closures)

- **What changed:** `scripts/claim.sh` now declares the claim's vendor on the worktree it
  creates (`git config --worktree gibson.agentVendor`) and wires the repo hooks for that
  worktree only. `.githooks/prepare-commit-msg` appends `Agent-Vendor: <vendor>` to every
  commit made on a declared lane; `.githooks/commit-msg` refuses a lane commit with no
  trailer, another vendor's trailer, a vendor `review-evidence` does not resolve, a
  `GIBSON_AGENT_VENDOR` that disagrees with the lane, or an author/committer email in the
  reserved `.invalid` domain. `scripts/setup-hooks.sh --vendor NAME` declares a lane made
  by hand. Sensors: `scripts/tests/setup-hooks.test.sh`, `scripts/tests/claim.test.sh`.
- **Why:** three lane PRs were closed on 2026-10-21 with `identity-unresolved` at review
  time — #506 (owner-identity commits, no trailer) and #503/#504 (trailer present, but
  authored as `codex@openai.invalid`, which GitHub maps to no login, so the trailer was
  never consulted). The reservation commit carried the trailer since #467; the real work
  after it did not. Review time was the last place to learn this; commit time is the first.
- **Migration note for forks:** nothing to do for an ordinary clone — an undeclared
  checkout is unchanged (the owner's commits need no trailer). Lanes created by
  `claim.sh` after this change are declared automatically; for an existing lane run
  `scripts/setup-hooks.sh --vendor <claude|codex|grok|devin>` inside it. `claim.sh`
  enables `extensions.worktreeConfig` once if it is off (refused, not forced, when
  `core.worktree` is set or `core.bare` is true). `git worktree add` copies the current
  worktree's `config.worktree`, so a lane cut by hand from a declared worktree inherits
  the declaration until re-declared. A lane whose git identity is a `.invalid` address
  cannot commit at all until `user.email` is an address GitHub resolves.

### New brand: ring logo and tagline (#406)

- **New mark:** a G made of two rings around an amber core. The outer ring is the
  Gibson, the inner ring is your coding agents, and the core is the model. The gaps
  line up at nine o'clock to form the one gated channel in.
- **New tagline:** "The governance harness for your coding agents." Short form:
  "Governance for coding agents." It replaces "The open source harness for
  vibecoders" in the README and on the docs home page.
- **Brand kit** in `assets/images/branding/` (`README.md` there): outlined SVG marks and
  lockups (light, dark, small, mono), PNG/ICO exports, colors and usage rules.
- **Migration note for forks:** the favicon, docs-site logo, icon, lockup and
  social-preview files keep their old names, so `_config.yml` and existing links work
  unchanged. If your fork overrides the logo in `local/`, nothing changes for you. To
  pick up the new tagline, update any copy you have that quotes the old one.

### Conventions contract + substrate-first roadmap (#190)

- **New `docs/CONVENTIONS.md`** — code & doc conventions for the harness repo
  itself, from the 2026-08-12 three-lens review (scripts A−, doc-system B−,
  CI/templates/security B−). Eight sections (shell, `.mjs`, Actions/templates,
  secrets, gate/control-plane, doc-system, lesson ledger, conditional
  vendoring); each rule defines a target and points to an existing pattern,
  retrofit batch, or owner decision. The appendix keeps enforcement separate
  from adoption and makes vendoring work conditional on a vendored tree.
- **ROADMAP.md gains a "Substrate first" track** ahead of the remaining phases:
  conventions + sensors land before new feature work. Introduces the meta-rule
  that a lesson's `Status` may not be `fixed` until Gibson's own shipped
  artifacts reflect it (fixed-in-target-only is `fix-pending (issue #N)`) —
  closing the gap where lessons were applied in adopting repos but not in the
  templates this repo ships.
- Fork-owner note: docs-only; no script, CI, or template behavior changes in
  this entry. The behavior changes arrive with the batch PRs.

### Dogfood prep (#96)

- **`scripts/dogfood-prep.sh`** — fail-closed overnight preflight (repo-slug match, HALT,
  budgets, runner recognition, print-prompt smoke); `--run` requires `--confirm YES`;
  goose runner rejected while live path parked.
- **`playbooks/dogfood-overnight.md`** — operator playbook (preflight → launch → kill
  switches → morning review).
- **`memory/dogfood/`** — append-only evidence template for journals and morning notes.
- **`scripts/tests/dogfood-prep.test.sh`** — 11 offline sensors.


Protected test-integrity CI template (issue #70 phase 2) — repository-only, inert until #68.

- **`ci/gibson-gate.yml`** — four isolated jobs on `pull_request` only:
  `test-integrity-resolve` → `test-integrity-base` + `test-integrity-head` →
  unique required-check name **`test-integrity`** (`if: ${{ always() }}`).
  Grading authority is always the merge-base copy of `scripts/test-integrity.mjs`
  (regular blob mode `100644`/`100755` only). Base and head capture run on
  separate runners with literal install + `TEST_COMMAND` from the trusted
  template (never PR-head `.agents/gate.json`). Artifacts carry role + exact
  source SHA + run-id/run-attempt; the final job treats them as hostile data
  (symlink / wrong role / wrong SHA / empty / malformed / >8 MiB fail closed).
  PR body is fetched with `pull-requests: read`, written as an inert file, and
  passed via `--waiver-file`. Workflow-level `permissions: {}`; jobs grant only
  `contents: read` (final also `pull-requests: read`). Every third-party action
  is pinned to a full immutable commit SHA; `persist-credentials: false`; no
  caches, secrets, environments, OIDC, self-hosted runners, path filters, or
  `continue-on-error`. Green gate + security-fast jobs remain, hardened the same
  way. **Does not** enable required checks or branch protection.
- **`scripts/tests/gate.test.sh`** — offline sensors for the phase-2 contract:
  failing-base 10→7 still compares, hostile always-green head helper ignored,
  head-deleted helper still graded by merge-base copy, exact/hidden/wrong/phantom
  waivers via `--waiver-file`, artifact validation (missing/empty/duplicate/
  wrong-SHA/wrong-role/symlink/malformed/oversized), prior-job failure still
  fails the final check, fork head-repo + exact SHA wiring, missing trusted
  helper → update/rebase message, least-permissions / immutable SHA / always()
  static pins. Phase-1 “must remain unwired” assertion replaced with this
  contract (not merely removed).
- **Docs / install guidance:** `docs/06-quality-gates.md`, `ci/README.md`,
  `scripts/README.md`, `playbooks/reviewer.md`, `skills/gibson-setup/SKILL.md`
  separate **template install** from **live activation**. Issue **#68** owns
  required-check / branch-protection audit and apply, canaries, CODEOWNERS /
  rulesets / fork policy / merge-queue policy. No target is “protected” until
  the exact live canaries prove the workflow ran and `test-integrity` is
  required. Merge-queue activation is blocked until equivalent `merge_group`
  support is implemented and canaried.
- **Migration:** copy the updated `ci/gibson-gate.yml`, vendor
  `scripts/test-integrity.mjs` (and `check-active-work.mjs`), calibrate gate
  placeholders + `TEST_COMMAND` on both capture jobs. Owner still must activate
  the required check under #68 — this release does not claim live enforcement.

The solo loop stops handing off work nobody reviewed (#55).

- **`scripts/loop.sh`** — the cross-vendor review in front of a supervisor handoff
  is now a gate rather than a notice. A **receipt** (`gibson/pre-handoff-review.receipt`)
  is written only when `second-opinion.sh` exits 0, and it names the runner, the
  reviewers, the head SHA, and the base branch *and* its exact tip. A stale
  `gibson/second-opinion.md` no longer satisfies the gate, a review of a head that
  has moved is not reused, and neither is a review of a base that has since
  advanced — a different base is a different diff. Reviews and handoffs resolve the
  target repo's own default branch from the remote instead of trusting stale local
  refs. No receipt, no handoff: the branch stays queued in loop-state.
  The routine pre-handoff review and the escalation review are now **two files with
  two meanings**: `--escalate-after` still owns `gibson/second-opinion.md`, the stall
  artifact `playbooks/loop-step.md` sends the next hat to read, while the mandatory
  review before every handoff writes `gibson/pre-handoff-review.md` and hands that
  file to the supervisor. They shared one path, so a green handoff silently
  overwrote the stall review the next hat had been told to open. The receipt is
  checked against the pre-handoff artifact, so a receipt whose review file has been
  deleted or emptied no longer passes.
  **Scope, stated plainly:** the receipt is an operational control over what the
  driver will do, **not** a tamper-proof one. It is a same-user file under
  `<repo>/gibson/`, so anything running as that user — including the agents the
  gate constrains — can write one. Isolating it is separate hardening (docs/22),
  and this change does not do it.
- **`scripts/devin-supervisor.sh`** — a pinned handoff (`--sha`, plus `--base-sha`)
  refuses to go out unless the branch exists on the remote and its tip still matches,
  and it describes the change by those exact commits rather than by branch names this
  clone may have stale copies of. The rendered message keeps a blank line before its
  `## Task` heading, so the pinned-SHA clause and the task do not arrive as one
  run-on line.
- **`scripts/check-active-work.mjs`** (new) — claim-isolation gate for CI
  `pull_request` runs. It diffs the merge base against the head, so appending your own
  claim passes while touching a claim that already existed on the base fails. Renames
  are scored as delete + add (`--no-renames`), because rename detection reports only
  the destination and would let a claim file be moved — to another claim id, or out of
  `docs/claims/` entirely — with its deletion invisible to the gate. Deleting a live
  claim is refused **even for the branch that owns it**: the ownership exemption covers
  renewing your own claim, not releasing it, which happens on main with
  `release-claim.sh` (docs/05). A base ref it cannot resolve is a loud error, never a
  green "no changed files".
  Changed paths are read **NUL-separated** (`-z`) and never trimmed: without that,
  git C-quotes every non-ASCII path, so `docs/claims/issue-7-café.md` arrived as
  `"docs/claims/issue-7-caf\303\251.md"`, failed the `docs/claims/` prefix test, and
  the whole non-ASCII half of the ledger went unchecked. The presence lookup
  addresses each path as a **literal pathspec** (`:(literal)`), so a claim filename
  containing `*`, `?`, `[…]` or a leading `:` is asked about as itself rather than as
  a pattern. A path whose bytes are not valid UTF-8 cannot survive Node's argv
  round-trip at all, so it is refused loudly instead of being classified as absent.
  Legacy `docs/active-work.md` rows are protected on the same `^issue-` shape
  `scripts/claims-status.sh` treats as live, instead of a narrower
  `[a-z0-9-]` one — ids like `issue-7_password_reset` and `issue-7.1-followup` were
  live to the fleet and invisible to the gate.
- **Sensors:** `scripts/tests/loop-handoff.test.sh`, `scripts/tests/second-opinion.test.sh`,
  and `scripts/tests/check-active-work.test.sh` pin the above in both directions —
  the ways each gate must fail closed and the ways it must still pass. They drive the
  real scripts against stubs and temp git repos; no network, no Devin API.
- **Docs:** `docs/22-devin-cloud-supervisor.md` records the receipt's scope and the
  isolation work it does not cover; `scripts/README.md` carries the new inventory rows.
- **Migration:** none for existing flags, but a `--supervisor devin` loop that
  previously handed off without a completed cross-vendor review will now hold the
  branch in loop-state instead. That is the intended behaviour change; supply
  `--reviewers` with a vendor distinct from `--runner` to let handoffs proceed.

One command in, target repos harness-neutral out.

- **`skills/`** (new) — a nested Claude Code skill layer: `/gibson <repo> [goal]`
  runs audit → resources → setup → direct → run. It wraps the existing scripts,
  playbooks, and doctrine rather than reimplementing them, so the harness keeps
  one source of truth and the owner gets one command. Install by symlinking into
  `~/.claude/skills` (`skills/README.md`). No script behaviour changed.
  The skills describe what the loop and supervisor actually do — including where a
  human still has to act — instead of implying the loop merges on its own. The
  `loop.sh`/supervisor gaps they were written against are the #55 gaps fixed in the
  entry above; `gibson-setup` installs the claim-isolation sensor that came with it.

- **`templates/target-repo/AGENTS-section.md`** — rewritten as a harness-neutral
  *Autonomous development contract*: the repo publishes gate commands, ground rules,
  hot files, deploy truth, and its human-only action list, naming no harness and no
  vendor. Any agent — this harness, a bare Claude Code or Codex session, something
  not written yet — can read it and take over. The coupling now points one way.
- **`templates/target-repo/gate.json`** → target's `.agents/gate.json`, the
  machine-readable twin of the gate commands. `scripts/gate.sh` and
  `scripts/gate-baseline.sh` read it first and accept a nested `gate` object so the
  file can carry other agent config.
- **Migration:** none required. `.gibson-gate.json` is still read as a fallback, so
  repos adopted earlier keep working; move the file when convenient.

The release hat stops re-diagnosing the same three merge calls.

- **`scripts/release-preflight.sh`** — read-only pre-merge verdict, exit 0 READY /
  1 BLOCKED / 4 ADMIN-CANDIDATE. Reads `closingIssuesReferences` so a partial ship
  cannot silently close its issue on negated prose (L-013); accepts a
  `VERDICT: APPROVE` comment as the review of record when GitHub's same-author rule
  makes a formal approval impossible, and grades it ADMIN-CANDIDATE rather than
  READY because branch protection still blocks the merge (L-015 / L-021); separates
  GitHub Actions `startup_failure` / no-steps / no-runner infra red from a step that
  actually failed (L-033). Tier C and `--launched` have no admin path at all.
- **`scripts/tests/release-preflight.test.sh`** — fixture-driven, fake `gh` on PATH,
  no network.
- **Playbooks:** `release.md` runs preflight as step 0 of stage 7 and documents how
  to read each verdict; `reviewer.md` documents the same-author `VERDICT:` fallback
  and that it is a review signal, not merge authorization.
- **Migration:** none. The script is additive; nothing calls it automatically.

release-claim stops half-finishing cleanup.

- **`scripts/release-claim.sh`** — commits the claim-row removal from a throwaway
  worktree on main, so it no longer needs (or moves) the canonical checkout and no
  longer strands rows when that checkout is on a feature branch or dirty (L-009).
  `--claim-id` releases one slice of a multi-slice issue and keeps `agent-claimed`
  while sibling rows remain (L-024). Label removal is re-read and verified instead
  of assumed (L-027). `--prefix` matches namespaced ids (`issue-template-<N>-*`) and
  `--repo` points the label call at a product repo that differs from the claim-table
  repo (L-036 / L-037). Unfinished cleanup now exits **3** and names what is still
  live rather than printing OK.
- **`scripts/tests/release-claim.test.sh`** — first shell test in the repo; the four
  lessons above are now sensors, not guide lines (Law 9).
- **Migration:** none. Existing `release-claim.sh <issue>` calls behave the same,
  except that a previously-silent partial cleanup is now a non-zero exit. Fleets
  that treat any non-zero as fatal should special-case 3 as "finish by hand".

Cloud supervisor + cross-vendor escalation for the solo loop.

- **`scripts/devin-supervisor.sh`** — one persistent Devin cloud session per repo
  (`ensure` / `status` / `wake` / `handoff`) that reviews finished branches and owns
  GitHub: PR, CI, and merge with `--merge`. Session id cached in
  `<repo>/gibson/devin-session.json`; a session that ended is replaced through
  `DEVIN_WEBHOOK_URL` (Devin webhook automation), falling back to the sessions API.
- **`scripts/second-opinion.sh`** — cross-vendor read-only review of a diff that
  refuses to let a runner review its own work (AGENTS.md Law 5, docs/20 rule 1).
- **`scripts/loop.sh`** — new `--escalate-after N`, `--reviewers`, and
  `--supervisor devin`. Escalation writes `gibson/second-opinion.md`; handoff is a
  file protocol: the agent sets `handoff: <branch>` in loop-state, the driver
  forwards it and clears the field.
- **Docs:** `docs/22-devin-cloud-supervisor.md` (escalation ladder, cost routing,
  merge authority), `adapters/devin/` including a launchd job for a resident
  loop on macOS.
- Migration: none — all new flags are off by default and the existing loop behaves
  exactly as before. Forks that render loop-state themselves may want to add the
  `handoff:` field.

The red-team playbook learns the Pale Fire class.

- **`scripts/injection-scan.sh`** (new) — flags zero-width, bidi-override, BOM and
  soft-hyphen characters in anything a model ingests (skills, prompts, recipes,
  shared config). Block's Goose disclosure hid U+200B/U+200C inside shared recipes:
  invisible in a git diff, fully tokenized by the LLM. Review cannot catch this, so
  the check has to be mechanical. Wired into red-team Phase 2.
- **`playbooks/red-team/PROTOCOL.md`** — new Phase-3 subsection on prompt injection
  and poisoned shared config (invisible payloads, untrusted content reaching a
  prompt, fleet config with no integrity verification, and what the granted tool
  surface lets an injected instruction actually do), plus a five-layer
  defense-in-depth checklist for agent-runtime targets that separates what Gibson
  audits from what the target must build. Fleet-distributed config with no integrity
  check is now a NOT READY blocker on its own.

Target repos stop knowing about The Gibson.

- **`templates/target-repo/AGENTS-section.md`** — rewritten as a harness-neutral
  *Autonomous development contract*: the repo publishes gate commands, ground rules,
  hot files, deploy truth, and its human-only action list, naming no harness and no
  vendor. Any agent — this harness, a bare Claude Code or Codex session, something
  not written yet — can read it and take over. The coupling now points one way.
- **`templates/target-repo/gate.json`** → target's `.agents/gate.json`, the
  machine-readable twin of the gate commands. `scripts/gate.sh` and
  `scripts/gate-baseline.sh` read it first and accept a nested `gate` object so the
  file can carry other agent config.
- **Migration:** none required. `.gibson-gate.json` is still read as a fallback, so
  repos adopted earlier keep working; move the file when convenient.

Claiming stops being the thing that conflicts.

- **`scripts/claim.sh`** — a claim is now one file, `docs/claims/issue-<N>-<slug>.md`,
  instead of an appended row in the shared `docs/active-work.md` table. Every lane
  was appending to the same last line, so the ledger meant to prevent collisions
  became the collision — and blocked green product PRs touching none of those
  issues (L-023). Separate paths cannot conflict.
- **`scripts/claim.sh`** also refuses a second claim on an already-claimed issue
  (L-028: two builders, same issue, different slugs, a wasted build each, twice).
  A deliberate slice passes `--slice`; scope overlap is still refused either way.
  It no longer moves your canonical checkout to commit the claim (L-009).
- **`scripts/claims-status.sh`** (new) — the single view the table used to give,
  generated rather than hand-maintained: `--issue`, `--markdown`, STALE after 24h.
- **`scripts/release-claim.sh`** — releases claim files and legacy rows alike.
- **`playbooks/release.md`** — when `gh pr merge` fails inside a pinned fleet
  worktree, merge via the API rather than force-checking-out main under a running
  lane (L-020).
- **Migration:** none required. Legacy `docs/active-work.md` rows are still read as
  live claims and still released, so existing lanes drain normally; new claims land
  as files. The table can be deleted once it is empty.


A skipped UX or DAST gate is now either earned or a failure.

- **`scripts/ux-surface.sh`** (new) — classifies a diff as UI-affecting or not, so
  `gibson-ux-eval` can skip a pure-library PR instantly instead of waiting five
  minutes on a preview it will never use (L-034). Per-repo patterns live in
  `.gibson/ux-surface.conf`; the defaults assume a conventional `app/`
  `components/` `public/` layout. If the script is not vendored, CI assumes UI.
- **`ci/ux-eval.yml`, `ci/security.yml`** — when a PR *does* touch a user-visible
  surface and no preview resolves, the job now **fails** instead of setting
  `skip=1` and reporting green. That silent skip took UX, ZAP, and the posture
  probe out of two Tier-B merges (L-012). `ux-eval` also annotates any run where
  the contract flows did not execute, so a hard-fail promotion cannot be closed on
  a path CI never ran (L-011).
- **`scripts/preview-url.sh`** — only accepts a deployment whose status is
  `success` (no more grading a still-building deployment), defaults to a 300s
  timeout under `CI`, and adds `--bypass` (uses `VERCEL_AUTOMATION_BYPASS_SECRET`
  for protected previews) and `--probe` (a 401/403 is reported as protection, not
  returned as a working URL).
- **Docs:** `docs/13-adoption.md` gains the preview-access secrets and the rule that
  a hard-fail promotion is unproven until the path has executed once.
- **Migration:** repos with protected previews **must** add
  `VERCEL_AUTOMATION_BYPASS_SECRET` or their UI PRs will now go red where they
  previously went green-by-skipping. That is the intended change, but it is not
  silent — set the secret and vendor `ux-surface.sh` in the same PR.

## v0.1.3 — 2026-07-24

Docs site: GitHub Pages + navigation + plain-English callouts.

- **Navigation:** just-the-docs front matter on operator docs, AGENTS, glossary,
  reading order; doctrine parent page with chapters 01–19 as children; secondary
  pages (roadmap, changelog, playbooks, adapters, examples, memory) rendered but
  `nav_exclude` so the sidebar stays clean.
- **Plain English:** callouts after the H1 on docs 01–19, AGENTS.md, GUIDE.md, and
  QUICKSTART.md for non-technical readers.
- **Footers:** prev / Home / next links at the bottom of each doctrine chapter.
- Migration: none. Forks that already published Pages will pick this up on sync.

## v0.1.0 — 2026-07-24

Initial public doctrine.

- Core: design docs 01–18, AGENTS.md contract (Ten Laws + Ask Contract),
  operator GUIDE, VIBECODING guide, memory seeds (L-001–L-005, D-001–D-004),
  target-repo templates, `gibson-gate.yml` CI template, script specs, roadmap.
- Fork model: `local/` overlay, ownership layers, sync loop, contribute-back
  rules (doc 18).
- Migration: n/a (first release).

## v0.1.2 — 2026-07-24

Documentation and tooling backlog (DOC-BACKLOG P0–P2) filled for first fleet run.

- **Playbooks:** nine role dispatch prompts, `loop-step.md`, `adopt.md`,
  `deploy-audit.md`, Operator message templates (`playbooks/templates/`).
- **Scripts:** claim/release-claim, gate-baseline/gate, decompose-lint,
  route-inventory, posture-probe, preview-url, loop, deploy-audit, upstream-sync
  (POSIX bash / plain Node, `--help` Ask Contract on each).
- **CI templates:** security.yml, ux-eval.yml, schema-guard.yml, retro.yml.
- **Depth:** worked examples (docs 04/07/08), troubleshooting guides, glossary,
  adapter READMEs (claude-code, codex, grok, hermes).
- **Operator docs:** QUICKSTART, FAQ, docs/00-INDEX, README Mermaid architecture
  diagram, GUIDE end-to-end walkthrough.
- Migration: none for forks. Optional: vendor new `scripts/` and `ci/` into
  adopted target repos at next adoption or burn-down PR.

## v0.1.1 — 2026-07-24

- Public release under Apache-2.0 (LICENSE + NOTICE; copyright Mark Hinkle).
- Product naming confirmed in doc 19: Foreman (orchestrator), CodeWright
  (vibecoding guide), Blueprint (the plan); business model = free add-on to the
  AIE subscription (D-005).
- Migration: none.
