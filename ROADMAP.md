---
title: "Roadmap"
nav_exclude: true
---

# ROADMAP

The Gibson dogfoods itself: each phase ships via its own pipeline, and phase
boundaries are working demos, not doc milestones.

## Release priorities · December 2026

### 1. Prove one user-visible fix from report to release

Make this the demonstration for [1.0 Trustworthy Autonomy](https://github.com/The-AIE/the-gibson/milestone/2), ahead of adding more runtimes. Use a small regression an adopter can recognize. For example, in a two-thread mail fixture, a draft reply should use only the selected thread. Show the failure on the starting revision, the passing regression test on the independently reviewed commit, and the same behavior on the released version.

Give the operator one readable [delivery receipt](https://github.com/The-AIE/the-gibson/issues/160) linking the report, reviewed commit, required checks, merge, released revision and observed result. Record elapsed time and every human intervention. A blocked run should identify the last verified step and the evidence still missing. Exercise the [release controls](https://github.com/The-AIE/the-gibson/issues/140) and publish the [unattended run journal](https://github.com/The-AIE/the-gibson/issues/645) for the separate [Gibson self-test](https://github.com/The-AIE/the-gibson/issues/96).

### 2. Show the operator why work is waiting

In [Agent Kontrol](docs/31-agent-kontrol.md), show which change is waiting, when the wait began, what evidence is missing, and which person or service can act next. Use the [review handoff](https://github.com/The-AIE/the-gibson/issues/562) as the first demonstration. An operator should be able to tell whether a reviewer is queued, reviewing an earlier commit, or waiting for a failed check, and follow the link to the underlying PR. When new evidence arrives, the view should identify the next action without asking the operator to reconstruct the timeline. The repository retains merge authority.

### 3. Measure what Gibson adds to an OpenHands worker

After the delivery demonstration, pilot [OpenHands](https://github.com/OpenHands/software-agent-sdk) as a worker on a small set of historical mail and conference-management issues. Run each issue twice from its pre-fix revision, once with the usual OpenHands workflow and once with Gibson's controls. Pin the worker, model, starting commit, tool access and budget across both runs. Freeze the acceptance tests before running, hide the original fix, alternate run order and have an independent evaluator score behavior without knowing which workflow produced it.

Report accepted fixes and failed attempts, operator minutes, elapsed time, total cost per accepted fix including retries, and defects missed in review. Use the results to decide which controls to keep or revise and whether wider OpenHands support earns a place in Phase 5. Reuse the [registered experiment format](paper/experiment/PROTOCOL.md) and [delivery pilot measures](docs/research/product-definition-to-release/12-learning-and-delivery-pilot.md).

## Substrate first — conventions before features (2026-08-12, #190)

Before the remaining phases take new feature work, the codebase itself becomes
the foundation for success: conventions written down, sensor-enforced, and
retrofitted. Rationale: the 2026-08-12 three-lens review found every tier's
flagship file already embodies part of the right rule (`ci/gibson-gate.yml`,
`scripts/tests/run-all.sh`, `scripts/formal-review.sh`) while the rest of that
tier drifts below it. Features built on that substrate inherit its drift.

- **[docs/CONVENTIONS.md](docs/CONVENTIONS.md)** is the contract: shell, `.mjs`,
  Actions/templates, secrets, gate/control-plane, doc-system, lesson ledger,
  and conditional vendoring. The appendix routes mechanical enforcement and
  separates owner decisions; retrofit batches land sensors with their fixes.
- **Order:** Batch D first (control-plane protected paths + secret handling —
  live exposure, tiny diffs), then A (CI hardening: pins, permissions,
  concurrency, visible skips), B (script conventions), C (doc sensors),
  E only if vendored material is introduced. Judgment-tier items (kill-switch canonical statement,
  phantom lesson IDs, waiver policy) stay owner-gated.
- **Meta-rule now in force:** a lesson is not `fixed` until Gibson's own shipped
  artifacts reflect it. Fixed-in-target-only is `fix-pending (issue #N)`, where
  the issue tracks the harness-side work.
- **Exit demo:** the self-gate runs the new sensors green on this repo, and a
  deliberately planted violation of each convention class fails CI.

## Phase 1 — Doctrine (this commit)
Design docs 01–15, operator guide, memory seeds, templates, specs. ✅

## Phase 2 — Enforcement minimum
- scripts: `claim.sh`, `gate.sh`/`gate-baseline.sh`, `preview-url.sh`, `loop.sh`
- ci: `gibson-gate.yml` live on one sandbox repo; security layers 1–3 hard-fail
- playbooks: `builder`, `reviewer`, `loop-step` (DOC-BACKLOG P0)
- Agent Kontrol patch: reviewer-absent → **block** (L-005); dispatched tasks run
  the claim protocol (docs/05 seam)
- **Demo:** one Tier A issue flows end-to-end on the sandbox, zero human touches.


## Dogfood status (issue #96)

- **Prep (this harness):** `scripts/dogfood-prep.sh` + `playbooks/dogfood-overnight.md` +
  `memory/dogfood/` evidence home — preflight and launch contract, offline sensors green.
- **Run (operator host):** the November 3 run launched after a green preflight.
  [Issue #645](https://github.com/The-AIE/the-gibson/issues/645) tracks the missing
  journal. The unattended outcome remains unverified until the evidence is recorded.
- **Parked (do not include in dogfood backlog):** live Goose path #28 / #33 / #36 and
  Mark-gated publish — operator deferred testing. Offline Goose enforce/session already
  landed (#35 / #134).

## Phase 3 — First real adoption
- Adopt one production repo (candidate: product-app — small, Vercel, active)
- Playwright ux-eval job vs. preview deployments; authz matrix + ZAP baseline
- Solo loop overnight on Grok against its backlog, digest via Hermes
- **Demo:** morning digest shows merged PRs Mark never touched + a queued Tier C gate.

## Phase 4 — The ratchet runs itself
- `retro.yml` weekly sweep + historian playbook; lessons → harness PRs measured
- Cost telemetry: cost-per-merged-PR per pool on the digest
- De-escalation review #1 (docs/15)
- **Demo:** a harness-improvement PR authored by an agent, triggered by a lesson,
  merged through the pipeline.

## Phase 5 — Scale-out
- Adopt TargetApp (its cos-* skills become thin wrappers over playbooks) and
  remaining portfolio repos
- Adapter READMEs tested on the secondary host fleet; pi adapter experiment
- Quarterly downward stress-test of controls; vector-memory decision revisit (D-001)

**Adoption is a ladder, not a switch (D-006).** "Adopt" above means rung 2 —
unattended loop. Rung 1 (target `AGENTS.md` + `ci/gibson-gate.yml`, coordinator
still human-driven) is available to any repo at any phase and does not wait on
Phase 4. TargetApp is on rung 1 as of 2026-08-01; it climbs to rung 2 only
once the Phase 4 ratchet closes on product-app.

## AQ externalization (from target-app #694, 2026-07-30)

Development-process machinery leaves product repos; the harness owns it
portably. Migrated here from target-app (originals closed with pointers):

- **Worker return evidence** (was #697/#702): coordinator derives Git/GitHub
  facts; a worker's PASS is never proof. Portable evidence collector.
- **Harness write-back + refactor hotspots** (was #696): scheduled runs report
  hotspots and reconcile state; they do not manufacture refactors.
- **Fleet control plane** (was #699): issue dispatch, exact-SHA review binding,
  reconciliation — GitHub-native, repo-agnostic.

- **Merge-queue controls** (was target-app #774/#847): audit-derived
  enforceable controls; serial integration queue (one head + Preview READY
  before next). Control-plane hardening, repo-agnostic.

Boundary rule proven in production 2026-07-29/30: repos keep only the thin
ENFORCEMENT layer (CI gates with teeth: build/tests, schema guards, DCO,
secrets, review-evidence until per-actor identity); all orchestration and
prescription lives here. See docs/20-multi-model-orchestration.md.
