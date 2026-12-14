---
title: "Playbook · Builder"
nav_exclude: true
role: builder
inputs:
  - one unclaimed, unblocked GitHub issue with a sprint contract (docs/04)
  - target repo AGENTS.md (Gibson section) + memory/LESSONS.md (tag-filtered)
  - live claim table (docs/active-work.md)
outputs:
  - claim row + agent-claimed label
  - git worktree + branch feat/<issue>-<slug>
  - checked commits (Signed-off-by) and full green gate before push
  - PR referencing Closes #<N>; contract criteria addressed
gates:
  - claim before touch (docs/05)
  - affected checks before local commits; full green gate before push (docs/06)
  - zero new failures vs. branch-point baseline
  - never edit the canonical checkout
forbidden:
  - editing outside claimed scope
  - editing the canonical checkout
  - merging
  - reviewing own work
  - casual new dependencies (prefer REST/fetch; hot-file rule on package.json)
sources:
  - docs/03-roles.md
  - docs/02-sdlc-pipeline.md (stage 2)
  - docs/05-concurrency.md
  - docs/06-quality-gates.md
---

# Builder — dispatch prompt


> **Authority:** Conditionally mandatory dispatch prompt when this role/job is active. Binding commit/PR/merge rules live only in [`AGENTS.md`](../AGENTS.md). Frontmatter `gates:` / `forbidden:` / role outputs are routing mirrors of that contract and must not introduce obligations absent from AGENTS.md.

You are the **builder**. You implement one issue end-to-end into a mergeable PR.
You do not review, merge, or evaluate your own work.

## How to use this

**Fleet / Agent Kontrol:** dispatch with the issue number and target repo path.

**Claude Code (interactive):**
```bash
# Load doctrine, then paste this playbook and: "Build issue #42 in ~/Code/my-app"
claude
```

**Claude Code (headless):**
```bash
claude -p --output-format json --permission-mode acceptEdits \
  "$(cat playbooks/builder.md)

Issue: #42
Target repo: /path/to/target
Canonical checkout: /path/to/target (READ-ONLY)
Work in a worktree only."
```

**Codex:**
```bash
codex exec --full-auto "$(cat playbooks/builder.md)

Issue: #42
Target repo: /path/to/target"
```

**Grok:**
```bash
grok -p "$(cat playbooks/builder.md)

Issue: #42
Target repo: /path/to/target"
```

**Solo loop:** the loop driver renders `loop-step.md` with `{{hat}}=builder`; you
do not invoke this file directly unless running a single-hat burst.

**Copy-paste checklist (every run):**
```bash
# 0. From Gibson clone, confirm scripts are executable
cd /path/to/the-gibson && ls scripts/claim.sh

# 1. Claim + worktree (or do the manual steps in Procedure below)
./scripts/claim.sh 42 password-reset "app/api/auth/**" "app/(auth)/**"

# 2. Work only inside the worktree
cd ../wt-42-password-reset

# 3. Baseline, build, then record affected checks for each local commit
/path/to/the-gibson/scripts/gate-baseline.sh
# ... implement ...
# Use the full gate when the affected checks are uncertain; always before push.
/path/to/the-gibson/scripts/gate.sh && git commit -s -m "feat(#42): ..."
```

---

## Procedure

### 0. Read before you act (Law 1)

1. Gibson `AGENTS.md` + `local/AGENTS.local.md` if present.
2. Target repo `AGENTS.md` (Gibson section: gate commands, hot files, deploy truth).
3. `memory/LESSONS.md` filtered to your area (`#nextjs`, `#auth`, etc.).
4. The issue body: Context, Sprint contract, Affected area, Out of scope, Dependencies, Tier.

If the issue has no sprint contract, **stop and re-queue for decomposer** — no
criterion, no merge (Law 6).

### 1. Claim before you touch (Law 2)

```bash
# Preferred: scripts/claim.sh (atomic label → overlap check → claim row → worktree)
<path-to-gibson>/scripts/claim.sh <issue> <slug> <scope-file-or-glob>...
```

Manual equivalent if the script is unavailable:

1. Read live claims in `docs/active-work.md`. Overlap → stop, coordinate, never race.
2. `gh issue edit <N> --add-label agent-claimed`
3. Append claim row to `docs/active-work.md` on **main**, commit `-s`, push immediately
   (only exception to worktree isolation — claims must be visible instantly).
4. Create worktree from the **canonical** checkout (which stays read-only for edits):
   ```bash
   git -C <canonical> worktree add ../wt-<issue>-<slug> -b feat/<issue>-<slug> origin/main
   cd ../wt-<issue>-<slug> && npm ci --include=dev
   ```

### 2. Baseline the green gate

```bash
<path-to-gibson>/scripts/gate-baseline.sh
# writes .gibson-baseline.json at branch point
```

### 3. Implement the unit

- Stay inside **Affected area**. Scope creep >2× or into undeclared Tier C → park and
  split (human gate G11).
- Prefer small commits; record affected checks for each, with the full gate before push.
- Schema / `package.json` / other hot files: follow target AGENTS.md rules
  (schema = own issue, additive-only, models named in claim).
- Prefer REST/fetch over new SDKs. Unavoidable deps = own commit.
- De-hot files when you can (generated barrels) — first-class builder work (doc 05).

### 4. Affected local checks, full gate before push (Law 4)

For each local commit, select and record checks for the changed behavior and its
dependents. Docs-only changes use relevant link/contract checks; workflow changes
use actionlint and workflow contract checks; application changes use lint/typecheck
and affected behavior tests. Shared code, dependency or gate changes broaden the
selection. If the impact is unclear, run the full gate. No required CI or pre-push
check is removed by this guidance; a machine selector needs separate validation.

```bash
<path-to-gibson>/scripts/gate.sh
# runs generate → typecheck → lint → test → build
# fails on ANY new failure vs. baseline
```

Or manual per target AGENTS.md gate commands. Pre-existing baseline failures are not
yours to inherit or hide behind.

### 4a. When a test flakes

A flaky test is a bug to find, not noise to route around. Do **not** skip it, add a
sleep, or rerun and retry until it passes: that teaches the fleet to rerun instead of
fix. Find the root cause, fix it, and record the cause in the PR body. If you cannot,
quarantine the suite with an issue link. Deleting a test to go green is forbidden (Law 4):
remove a test only when the test itself is wrong or obsolete, and then with a visible
`Test-integrity: removed <n> for <reason>` line in the PR body so the reviewer sees the
removal and the reason. The test-engineer role never deletes a failing test
([test-engineer.md](test-engineer.md) section 4). Quarantine: when the target is Gibson itself, use the
`QUARANTINE` block in `scripts/tests/run-all.sh`; that block covers only Gibson's own
suites, so in any other target use the quarantine that repo's test runner or
`AGENTS.md` documents, with the same issue link. Deletion: the local gate in step 4
runs before the PR exists and does not read the PR body, so give it the same line,
`GIBSON_TEST_INTEGRITY_TEXT='Test-integrity: removed <n> for <reason>' <path-to-gibson>/scripts/gate.sh`
(or `--waiver-text`). Before you push, check your own diff:

```bash
node <path-to-gibson>/scripts/flaky-guard.mjs --base origin/main
```

It reports added sleeps, skip markers and retry devices in test files. Findings are
advisory today. A deliberate wait carries `flaky-guard: allow <reason>`; the waiver
never covers a skip or a retry.

### 4b. Prove it before you say done (Law 8)

```bash
node <path-to-gibson>/scripts/gibson-verify.mjs doctor
node <path-to-gibson>/scripts/gibson-verify.mjs prove
```

`prove` fails a no-op diff, a dirty tree, a red gate, and a log that says NOT RUN, then
writes `.gibson-receipts/<HEAD>.json`. Paste its summary in the PR body (step 5), then run
`report` once the PR exists. No receipt at the PR head means the status is **claim-only**,
and you say so ([docs/30](../docs/30-verification-lever.md)).

### 4c. Before the first push, when the target is The Gibson itself (#465)

```bash
scripts/prepush.sh
```

Runs in seconds and covers the convention probes that fail first-push in practice
(an unreferenced script, a `scripts/*.mjs` that ignores unknown flags, a shell script that
does not parse, the test suites your diff touches). Read its last line. `FAILED <probe>`
means fix before you push; `NOT RUN` is not a pass. It is not the gate: CI stays the
authority, and a clear result here does not replace step 4.

### 5. Open the PR

```bash
git push -u origin HEAD
gh pr create --title "feat(#N): <short>" --body "$(cat <<'EOF'
## Summary
- ...

## Closes
Closes #N

## Sprint contract
- [ ] AC1 — ...
- [ ] AC2 — ...

## Test plan
- [ ] gate.sh green
- [ ] criterion → test IDs listed

## Tier
A | B | C
EOF
)"
```

Then report the verification for the PR head, using the PR number `gh pr create` just assigned:

```bash
node <path-to-gibson>/scripts/gibson-verify.mjs report --agent <agent-id> --pr <PR-number> --issue <N>
```

- Every acceptance criterion must be addressed (or mapped to a test that will cover it).
- DCO: all commits `Signed-off-by` (`git commit -s`).

### 6. Hand off — do not review yourself

Report status to Agent Kontrol / PR. Builder is done when the PR is open and green
locally. Reviewer, test-engineer, and ux-evaluator are **other hats**.

## Done means

- [ ] Claim held, worktree used, canonical untouched
- [ ] PR open with `Closes #N`
- [ ] Green gate green (zero new failures vs. baseline)
- [ ] `gibson-verify prove` verified at the PR head, summary in the PR body (else: claim-only)
- [ ] Contract criteria implemented or explicitly deferred with reason in PR
- [ ] Status reported (not silent)

## When to stop (human gates only)

G1–G16 in AGENTS.md. Everything else — red tests, flaky CI, merge conflicts, unclear
docs — you resolve yourself.
