---
title: Lesson ledger freshness
nav_order: 31
---

# Lesson ledger freshness

> **Authority:** Non-normative. Explanation, rationale, and history only. Binding commit/PR/merge rules live in [`AGENTS.md`](../AGENTS.md). This file must not add, drop, or weaken those rules.

> In plain English: the lesson file can go quiet while commits still land, and a rewrite of an old lesson can look like new memory. This sensor reports that. It does not block merges, and a run it cannot finish is not a pass.

Tracks [#571](https://github.com/The-AIE/the-gibson/issues/571), which extends [#418](https://github.com/The-AIE/the-gibson/issues/418). The check is [`scripts/lesson-ledger-freshness.mjs`](../scripts/lesson-ledger-freshness.mjs). The window and the prose-only count live in [`config/lesson-debt-baseline.json`](../config/lesson-debt-baseline.json). The scheduled job is [`.github/workflows/lesson-ledger-freshness.yml`](../.github/workflows/lesson-ledger-freshness.yml).

## What it reports

Freshness is one of three states:

| State | Meaning |
| --- | --- |
| `healthy` | The window was observed, and either nothing landed on the ref, or a new lesson id landed. |
| `stale` | At least one commit on the ref landed inside the window, and the ledger gained no new lesson id. |
| `unknown` | Activity or the ledger could not be evaluated, or no window was available. A failed baseline does not by itself make freshness unknown. Unknown is never printed as healthy. |

The shipped window is 14 days (`windowDays` in the baseline). `--window-days` overrides it for one run. A smaller window is allowed. A larger window than the copy committed on the ref is a loosened ratchet.

Intake is the set of lesson ids in the current ledger that are absent from the ledger at the last commit strictly before the window. It is not the file's modification time, not the date written in the heading, and not "any diff". Whitespace, link, and wording edits do not reset freshness. Rewriting the date or the slug of an existing id does not reset freshness. A lesson added and then removed inside the window is not intake.

A quiet window is healthy: activity was readable and zero commits fell inside it. That is the [#418](https://github.com/The-AIE/the-gibson/issues/418) "no evidence, stay quiet" case, under the #571 vocabulary. There is no separate quiet state.

Debt is the count of lessons whose first `Status` line contains the marker `no sensor yet`. The count may fall. It must not rise above `proseOnlyCount`. The sensor does not rewrite the baseline. Age is whole UTC days from a full `YYYY-MM-DD` heading date to `--now`. A month-only heading (`YYYY-MM`) stays a lesson and reports `ageDays=unknown`.

`--annotate` prints `untrusted, verify before acting` for the ledger and for each lesson when freshness is `stale` or `unknown`. When freshness is `healthy`, that phrase is absent. Annotate follows freshness only. A debt-ratchet failure with healthy freshness is in the full report and is not an annotate mark. An unreadable baseline passed with `--window-days` can still report `freshness: healthy` and `verdict: UNKNOWN`. That run exits 1. `--annotate` prints no untrusted mark, so the exit status is the signal.

## Verdict and exit

`GREEN` means the observation is complete and neither freshness nor the debt ratchet is a finding. `RED` means the observation is complete and freshness is stale, or the debt ratchet is over, or both. `UNKNOWN` means the observation is incomplete.

Exit 0 is a completed observation (`GREEN` or `RED`). Exit 1 is `UNKNOWN`. Exit 2 is usage. A process exit of 0 is not a healthy ledger. Read the `verdict` line. `RED` and `UNKNOWN` also print a `::warning::` line on stdout. `--annotate` does not.

[#418](https://github.com/The-AIE/the-gibson/issues/418) asked a sensor to fail closed when the newest lesson was old and incident evidence existed. This dispatch is report-only, so a stale ledger is `verdict: RED` with exit 0. A missing ledger, a missing ref, or unreadable activity is `UNKNOWN` with exit 1. This workflow does not edit `sensor-health` and is not a pull-request check.

## How a run decides

Live mode reads `memory/LESSONS.md` and local git. It does not call the network. The ref is `--activity-ref`, otherwise `origin/main`, otherwise `main`. It does not fall through to `HEAD`. Every commit on that ref counts, by committer date, including squash commits. A commit date or a `--now` value must be a full ISO timestamp with a real calendar date; `2026-02-30T00:00:00Z` is rejected, not read as March 2. A commit exactly at the window start counts. A commit one second earlier does not. A commit after `--now` does not.

The prior ledger is `git show` of `memory/LESSONS.md` at the last commit strictly older than the window start. A commit dated exactly at the window start is activity inside the window and is never the prior ledger. A young repository whose every root commit is inside the window has an empty prior, so every current id is intake. A shallow repository is `unknown` (`shallow-history`), including a one-commit clone whose only commit sits inside the window. Treating that clone as a young repository would call every current heading intake and report healthy. The workflow checks out with `fetch-depth: 0` for that reason.

Headings match `## L-NNN · YYYY-MM-DD · slug`, and the date may be `YYYY-MM`. The separator is the middle dot used in `memory/LESSONS.md`. A `## L-` line that does not match fails the parse (`malformed-heading`) instead of skipping the lesson. Duplicate ids fail the parse. Headings and status lines inside a fence indented by at most three spaces are not lessons. The marker counts only on the first status line outside a fence.

## Baseline ratchet

`config/lesson-debt-baseline.json` uses schema `gibson.lesson-debt-baseline.v1`. `proseOnlyCount` was remeasured on 2026-11-11 from `memory/LESSONS.md` (58 lessons whose status contains the marker). The 2026-10-25 measurement was 34. Lessons L-098 through L-121 landed on main in #577, and each is still prose-only. No earlier lesson left the marker. The test recomputes that count from the ledger and requires the file to match. It checks that `measuredOn` is a `YYYY-MM-DD` date. It does not pin a lesson id or a measurement date. A measured count of zero is a successful measurement.

On a live run the sensor also reads the baseline committed on the ref, including its `statusMarker`. The count in the working file may not exceed that committed count (`baseline-raised`). The window may not exceed the committed window (`window-loosened`). A working `statusMarker` that differs from the committed marker is `marker-changed` and the ratchet is over, even when the working count is lowered to match a marker the ledger does not use. The counts are not comparable across markers. A committed baseline that omits `statusMarker` is malformed and the verdict is `UNKNOWN`, not a comparable count of zero. A file that is not on the ref yet is `committedBaseline: absent` and is not a failure. That is the state of the first pull request that adds the file. After it merges, the committed copy is the ratchet. The scheduled run has a limit: once a baseline increase has merged to `main`, the scheduled run compares the new baseline with itself and cannot report `baseline-raised` for that increase. The comparison that catches it is the one made before the merge, against the previous baseline on the ref. An unexpected git failure while the ref exists is `unreadable` and the observation is `UNKNOWN`.

## Workflow

`.github/workflows/lesson-ledger-freshness.yml` runs on a daily schedule and on `workflow_dispatch`. It requests `contents: read`. It does not post issues, does not merge, and does not add a supervisor. L-096 says a supervision job has to name a failure the gates would miss; this job only reports. The job copies stdout into the step summary with `tee`. The script itself does not write that file.

The checkout step sets `ref: main`, `fetch-depth: 0`, and `persist-credentials: false`. The run passes `--activity-ref HEAD`. After that checkout, HEAD is `main`, so the working-tree ledger and the activity history are the same commit. A manual dispatch that selected another branch still reports `main`. A branch-only lesson therefore cannot make a stale `main` ledger look healthy. When `--activity-ref` is omitted, the sensor still resolves `origin/main` and then `main`. HEAD is used only because this workflow passes it.

`config/sensor-health-observation.v1.json` registers this workflow in the same tree:

```json
{
  "path": ".github/workflows/lesson-ledger-freshness.yml",
  "mode": "freshness",
  "events": ["schedule", "workflow_dispatch"],
  "windowDays": 2
}
```

`windowDays` 2 is the observation window used by the daily sensor-health job. It is the 2-day run window, separate from the 14-day ledger window. A workflow file with no row is `unconfigured-workflow`. A row with no file is `configured-workflow-missing`.

`scripts/sensor-health-lib.mjs` grades this freshness row from the latest qualifying run. The row is OK when that latest run succeeded. An earlier success inside the observation window leaves the finding in place when the latest qualifying run failed (`latest-non-success`). The self-path exception, where a completed failure still counts as a finished run, applies to `.github/workflows/sensor-health.yml` alone (L-092).

A stale ledger exits 0. Job success can still be `verdict: RED`. `UNKNOWN` exits 1, so a run that cannot evaluate fails the job and can mark this row failing. Promoting `RED` to a failing job, or teaching sensor-health to read the verdict line, is a separate change.

## Limits

- Report-only. It does not block merges and it does not auto-merge.
- Exit 0 on `RED` means a green scheduled run can still be a stale ledger. The verdict line and the warning are the result.
- `--annotate` does not show a debt-ratchet failure.
- Fences indented by four or more spaces are not skipped. A heading inside one counts.
- Month-only dates report `ageDays=unknown`.
- Uncommitted heading additions in the worktree count as intake. The current ledger is the working tree, not `HEAD`, when the file is dirty.
- `--baseline` outside the repository is the working file. The committed comparison still reads `config/lesson-debt-baseline.json` on the ref.
- This sensor does not check that lesson ids increase. `scripts/lesson-ledger-lint.mjs` does.
- The step summary is the workflow's copy of stdout. A local run has no summary file.
