#!/usr/bin/env bash
# flaky-guard.test.sh — flaky-test papering-over sensor (scripts/flaky-guard.mjs, #756).
set -uo pipefail
SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/../.." && pwd)
cd "$REPO_ROOT" || exit 1
PASS=0
FAIL=0
ok() { echo "  ok — $*"; PASS=$((PASS + 1)); }
bad() { echo "  FAIL — $*"; FAIL=$((FAIL + 1)); }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/flaky-guard.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
SENSOR="scripts/flaky-guard.mjs"
FX="scripts/tests/fixtures/flaky-guard"
MIXED="$FX/mixed.diff"
CLEAN="$FX/clean.diff"

# Hermetic: the suite may itself run under Actions; only the explicit test opts in.
run() { env -u GITHUB_ACTIONS node "$SENSOR" "$@"; }

[[ -f "$SENSOR" ]] && ok "sensor present" || bad "missing $SENSOR"
[[ -f "$MIXED" && -f "$CLEAN" ]] && ok "fixtures present" || bad "missing fixtures under $FX"

run --help >/dev/null 2>&1 && ok "--help exits 0" || bad "--help failed"
help=$(run --help 2>&1)
[[ "$help" == *"WHAT IT DOES"* && "$help" == *"WHY / RISKS"* && "$help" == *"USAGE"* && "$help" == *"EXIT"* ]] && ok "--help is Ask-Contract style (what / why / risks / usage / exit)" || bad "--help is not Ask-Contract style: $help"

# --- report-only: findings never fail the run
out=$(run --diff "$MIXED" 2>&1); rc=$?
[[ $rc -eq 0 ]] && ok "report-only exits 0 with findings" || bad "report-only rc=$rc"
[[ "$out" == *"9 finding(s) in 6 test file(s), 1 waived (report-only)"* ]] && ok "summary line counts findings, files and waivers" || bad "wrong summary: $out"

# --- exact findings, not just a count
json=$(run --diff "$MIXED" --format json 2>&1)
node -e '
  const j = JSON.parse(process.argv[1]);
  const want = [
    "scripts/tests/a.test.sh:10:sleep", "web/app.test.ts:5:skip", "web/app.test.ts:6:sleep",
    "playwright.config.ts:3:retry", "tests/test_x.py:1:skip", "tests/test_x.py:4:sleep",
    "tests/w.test.js:3:sleep", "tests/n.test.js:1:waiver-no-reason", "tests/n.test.js:1:sleep",
  ].sort();
  const got = j.findings.map((f) => `${f.path}:${f.line}:${f.id}`).sort();
  if (JSON.stringify(got) !== JSON.stringify(want)) { console.error("got", got); process.exit(1); }
  if (j.waived !== 1 || j.files !== 6 || j.mode !== "report-only") process.exit(2);
' "$json" && ok "json lists exactly the expected path:line:id findings" || bad "findings differ: $json"

# --- what must NOT be flagged
for path in "src/app.ts" "tests/NOTES.md" "scripts/tests/fixtures/x/foo.test.sh" "tests/old.test.sh" "tests/gone.test.sh"; do
  [[ "$json" != *"\"$path\""* ]] && ok "not flagged: $path" || bad "wrongly flagged: $path"
done
node -e '
  const f = JSON.parse(process.argv[1]).findings.filter((x) => x.path === "tests/w.test.js");
  if (f.some((x) => x.line === 2)) process.exit(1);
  if (!f.some((x) => x.line === 3 && x.id === "sleep")) process.exit(2);
' "$json" && ok "reasoned waiver covers the next line only; the line after it is still flagged" || bad "waiver scope wrong"

# --- strict promotes findings to a failure; a clean diff stays green
run --diff "$MIXED" --strict >/dev/null 2>&1; rc=$?
[[ $rc -eq 1 ]] && ok "--strict exits 1 with findings" || bad "--strict rc=$rc"
(cd "$TMP" && node "$REPO_ROOT/$SENSOR" --diff "$REPO_ROOT/$CLEAN" --strict >"$TMP/clean.out" 2>&1); rc=$?
[[ $rc -eq 0 ]] && ok "--strict exits 0 on a clean diff (todo and prose are fine)" || bad "clean diff rc=$rc: $(cat "$TMP/clean.out")"
[[ ! -e "$TMP/PWNED" ]] && ok "diff text is inert, never evaluated" || bad "diff text was executed"

# --- usage errors fail closed with exit 2
run --bogus >/dev/null 2>&1; rc=$?
[[ $rc -eq 2 ]] && ok "unknown flag exits 2" || bad "unknown flag rc=$rc"
run --diff >/dev/null 2>&1; rc=$?
[[ $rc -eq 2 ]] && ok "missing value exits 2" || bad "missing value rc=$rc"
run --diff "$MIXED" --format yaml >/dev/null 2>&1; rc=$?
[[ $rc -eq 2 ]] && ok "bad --format exits 2" || bad "bad --format rc=$rc"
run --diff "$TMP/does-not-exist.diff" >/dev/null 2>&1; rc=$?
[[ $rc -eq 2 ]] && ok "unreadable diff exits 2" || bad "unreadable diff rc=$rc"

# --- git mode: only ADDED lines count; an old wait in base never fires
R="$TMP/repo"
mkdir -p "$R/tests"
git_in() { git -C "$R" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
git init -q -b main "$R" 2>/dev/null || { git init -q "$R"; git_in checkout -q -b main; }
printf 'old=1\nsleep 3\n' >"$R/tests/old.test.sh"
git_in add -A && git_in commit -q -m base
git_in checkout -q -b work
printf 'old=1\nsleep 3\nsleep 7\n' >"$R/tests/old.test.sh"
git_in add -A && git_in commit -q -m change
out=$(cd "$R" && env -u GITHUB_ACTIONS node "$REPO_ROOT/$SENSOR" --base main --head work --format json 2>&1); rc=$?
node -e '
  const j = JSON.parse(process.argv[1]);
  const f = j.findings;
  if (f.length !== 1 || f[0].path !== "tests/old.test.sh" || f[0].line !== 3) { console.error(f); process.exit(1); }
' "$out" && ok "git mode flags only the added wait, not the one already in base" || bad "git mode wrong (rc=$rc): $out"
(cd "$R" && env -u GITHUB_ACTIONS node "$REPO_ROOT/$SENSOR" --base nope --head work >/dev/null 2>&1); rc=$?
[[ $rc -eq 2 ]] && ok "unresolvable base ref exits 2" || bad "bad ref rc=$rc"

# --- Actions annotations
out=$(GITHUB_ACTIONS=true node "$SENSOR" --diff "$MIXED" 2>&1)
[[ "$out" == *"::warning file=web/app.test.ts,line=5,title=flaky-guard skip::"* ]] && ok "Actions run emits a ::warning:: annotation" || bad "no annotation: $out"

# --- edge cases (independent review: GLM 5.3)
EDGE="$FX/edge.diff"
node -e '
  const j = JSON.parse(process.argv[1]);
  const got = j.findings.map((f) => `${f.path}:${f.line}:${f.id}`).sort();
  const want = ["tests/e.test.js:2:sleep", "tests/e.test.js:3:sleep", "tests/a:b,c.test.js:1:sleep"].sort();
  if (JSON.stringify(got) !== JSON.stringify(want)) { console.error("got", got); process.exit(1); }
' "$(run --diff "$EDGE" --format json 2>&1)" && ok "an added line starting '++ ' is content, not a file header; arrow setTimeout is caught" || bad "edge findings differ"
out=$(GITHUB_ACTIONS=true node "$SENSOR" --diff "$EDGE" 2>&1)
[[ "$out" == *"::warning file=tests/a%3Ab%2Cc.test.js,line=1,"* ]] && ok "annotation properties are escaped (no workflow-command injection)" || bad "annotation not escaped: $out"

# --- rerun loops around direct test commands; timer delay vs callback argument
LOOPS="$FX/loops.diff"
node -e '
  const j = JSON.parse(process.argv[1]);
  const got = j.findings.map((f) => `${f.path}:${f.line}:${f.id}`).sort();
  const want = [
    "scripts/tests/loop.test.sh:1:retry", "scripts/tests/loop.test.sh:2:retry", "scripts/tests/loop.test.sh:3:retry",
    "scripts/tests/loop.test.sh:4:retry", "scripts/tests/loop.test.sh:5:retry",
    "tests/timer.test.js:2:sleep", "tests/timer.test.js:5:sleep", "tests/timer.test.js:6:sleep",
  ].sort();
  if (JSON.stringify(got) !== JSON.stringify(want)) { console.error("got", got); process.exit(1); }
' "$(run --diff "$LOOPS" --format json 2>&1)" && ok "until/while loops around pytest, vitest, jest and npm test are caught; a number inside the timer callback is not a delay; a delay after a block comment is" || bad "loop/timer findings differ"
run --diff "$LOOPS" --strict >/dev/null 2>&1; rc=$?
[[ $rc -eq 1 ]] && ok "--strict fails on the rerun loops" || bad "strict rc=$rc"

# --- review round 3 (#761): recall gaps, waiver scope, hostile input
REVIEW="$FX/review.diff"
node -e '
  const j = JSON.parse(process.argv[1]);
  const got = j.findings.map((f) => `${f.path}:${f.line}:${f.id}`).sort();
  const want = [
    "tests/retry.test.ts:1:retry", "tests/retry.test.ts:2:retry", "tests/retry.test.ts:3:retry", "tests/retry.test.ts:4:retry",
    "tests/skip.test.ts:1:skip", "tests/skip.test.ts:2:skip", "tests/skip.test.ts:3:skip", "tests/skip.test.ts:4:skip",
    "tests/sleep.test.js:1:sleep", "tests/sleep.test.js:5:sleep", "tests/sleep.test.js:6:sleep", "tests/sleep.test.js:7:sleep",
    "tests/sleep.test.js:8:sleep", "tests/sleep.test.js:9:sleep",
    "tests/test_async.py:1:sleep", "tests/test_async.py:2:sleep", "tests/it.rs:1:sleep",
    "tests/waive.test.js:4:skip", "tests/waive.test.js:5:retry",
    "package.json:1:retry", "pytest.ini:1:retry", ".github/workflows/ci.yml:1:retry", ".mocharc.json:1:retry", "vite.config.ts:1:retry",
  ].sort();
  if (JSON.stringify(got) !== JSON.stringify(want)) { console.error("got", got); process.exit(1); }
  if (j.waived !== 1) { console.error("waived", j.waived); process.exit(2); }
' "$(run --diff "$REVIEW" --format json 2>&1)" && ok "review.diff: conditional/Vitest/Mocha/Cypress retries, skipIf/this.skip/pending, multi-line and commented timers, asyncio/bare/Rust sleeps, runner manifests; zero delay, retries: 0, skip: false and pip --retries stay clean; a waiver in context covers an edited wait and never a skip or retry" || bad "review.diff findings differ"

# CRLF input (a diff saved on Windows) must scan the same lines
awk '{ printf "%s\r\n", $0 }' "$MIXED" >"$TMP/crlf.diff"
out=$(run --diff "$TMP/crlf.diff" 2>&1)
[[ "$out" == *"9 finding(s) in 6 test file(s), 1 waived"* ]] && ok "a CRLF diff gives the same findings" || bad "CRLF diff: $out"

# --format json under Actions: stdout is one JSON document, annotations go to stderr
GITHUB_ACTIONS=true node "$SENSOR" --diff "$MIXED" --format json >"$TMP/gha.out" 2>"$TMP/gha.err"
node -e 'JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"))' "$TMP/gha.out" 2>/dev/null && grep -q '^::warning file=web/app.test.ts,line=5,' "$TMP/gha.err" \
  && ok "json stdout stays valid JSON under Actions; annotations are on stderr" || bad "json under Actions: $(head -c 200 "$TMP/gha.out") / $(head -c 200 "$TMP/gha.err")"

# a large report read through a pipe arrives whole
{
  printf 'diff --git a/tests/big.test.js b/tests/big.test.js\n--- a/tests/big.test.js\n+++ b/tests/big.test.js\n@@ -0,0 +1,20000 @@\n'
  awk -v line="$(sed -n 5p "$MIXED")" 'BEGIN { for (i = 0; i < 20000; i++) print line }'
} >"$TMP/big.diff"
big=$(run --diff "$TMP/big.diff" --format json | node -e 'let s = ""; process.stdin.on("data", (c) => (s += c)).on("end", () => { try { console.log(JSON.parse(s).findings.length); } catch { console.log("truncated at " + s.length); } });')
[[ "$big" == "20000" ]] && ok "a 20000-finding json report survives a pipe intact" || bad "piped json report: $big"

# git mode: a ref that looks like an option is refused, never handed to git
(cd "$R" && env -u GITHUB_ACTIONS node "$REPO_ROOT/$SENSOR" --base "--output=$TMP/leak" --head work >/dev/null 2>&1); rc=$?
[[ $rc -eq 2 && -z "$(ls "$TMP" | grep '^leak' || true)" ]] && ok "--base starting with '-' exits 2 and writes nothing" || bad "option-shaped --base rc=$rc: $(ls "$TMP")"
(cd "$R" && env -u GITHUB_ACTIONS GIBSON_PR_BASE="--output=$TMP/leak2" node "$REPO_ROOT/$SENSOR" --head work >/dev/null 2>&1); rc=$?
[[ $rc -eq 2 && -z "$(ls "$TMP" | grep '^leak2' || true)" ]] && ok "GIBSON_PR_BASE starting with '-' exits 2 and writes nothing" || bad "option-shaped GIBSON_PR_BASE rc=$rc"

# git mode: repo diff config (external diff, noprefix, relative) does not blind the scan
git_in config diff.external true
git_in config diff.noprefix true
git_in config diff.relative true
out=$(cd "$R/tests" && env -u GITHUB_ACTIONS node "$REPO_ROOT/$SENSOR" --base main --head work --format json 2>&1); rc=$?
node -e '
  const f = JSON.parse(process.argv[1]).findings;
  if (f.length !== 1 || f[0].path !== "tests/old.test.sh" || f[0].line !== 3) { console.error(f); process.exit(1); }
' "$out" 2>/dev/null && ok "diff.external / diff.noprefix / diff.relative in repo config do not change the findings" || bad "porcelain config changed the scan (rc=$rc): $out"
git_in config --unset diff.external; git_in config --unset diff.noprefix; git_in config --unset diff.relative

# git mode: a waiver already in base still covers the wait edited under it; a deleted test file is not read
printf '// flaky-guard: allow waits for upstream debounce\nawait sleep(2500);\n' >"$R/tests/w.test.js"
printf 'sleep 1\n' >"$R/tests/gone.test.sh"
git_in add -A && git_in commit -q -m waived-base
git_in checkout -q -b work2
printf '// flaky-guard: allow waits for upstream debounce\nawait sleep(3000);\n' >"$R/tests/w.test.js"
git_in rm -q tests/gone.test.sh
git_in add -A && git_in commit -q -m edit-under-waiver
out=$(cd "$R" && env -u GITHUB_ACTIONS node "$REPO_ROOT/$SENSOR" --base work --head work2 --format json 2>&1); rc=$?
node -e '
  const j = JSON.parse(process.argv[1]);
  if (j.findings.length !== 0 || j.waived !== 1) { console.error(j); process.exit(1); }
' "$out" 2>/dev/null && ok "git mode: editing a wait under an unchanged waiver stays waived" || bad "context waiver not honored (rc=$rc): $out"

# --- git mode: pathspecs (#761). git must emit every path fileKind() accepts and little else.
# The commit is built in the index, so odd names and case pairs work on any filesystem.
P="$TMP/ps"
git init -q "$P"
cat >"$TMP/pathspec-eq.mjs" <<'JS'
import { execFileSync } from "node:child_process";
import { mkdirSync } from "node:fs";
import { pathToFileURL } from "node:url";
const [repo, sensor] = process.argv.slice(2);
const { fileKind, testPathspecs } = await import(pathToFileURL(sensor));
const git = (args, input) => execFileSync("git", ["-c", "user.name=t", "-c", "user.email=t@example.invalid", ...args], { cwd: repo, encoding: "utf8", input }).trim();
const paths = [
  ...["mjs", "cjs", "js", "jsx", "ts", "tsx", "py", "rb", "go", "java", "kt", "rs", "sh", "bash", "zsh"].map((e) => `tests/ext.${e}`),
  "test/a.go", "src/deep/__tests__/x/y.tsx", "e2e/.js", "spec/a.rb", "web/app.test.ts", "web/app.spec.x.y.mjs", ".test.sh",
  "-dash.test.js", "--output=x.test.js", ":(top)colon.test.js", "sp ace/tests/a b.sh", "tests/[x]/a*b?.test.cjs", "tests/Fixtures/c.test.js",
  "pkg/test_x.py", "pkg/x_test.go", "a_test.rb", "_test.py", "sub/jest.config.ts", "vite.config.js", "playwright.config.ts",
  "vitest.config.mts", "cypress.config.cjs", ".mocharc", "x/.mocharc.json", "package.json", "a/b/tox.ini", "pyproject.toml",
  "pytest.ini", "setup.cfg", ".github/workflows/ci.yml", "sub/.github/workflows/x.yaml",
  // rejected by fileKind()
  "src/app.ts", "Tests/b.js", "tests/A.JS", "tests/notes.md", "tests/fixtures/d.test.js", "a/__snapshots__/package.json",
  "__fixtures__/jest.config.js", "testing/a.js", "mytests/a.js", "a.test", "x.testing.js", "contest_x.py", "Package.json",
  "jest.config", ".github/workflows/sub/ci.yml", ".github/ci.yml", "vendor/big.lock",
  // rejected, yet matched by a glob whose `*` is empty: the whole of the extra width
  "jest.config.", "test_.py",
];
const empty = git(["hash-object", "-t", "tree", "-w", "--stdin"], "");
const blob = git(["hash-object", "-w", "--stdin"], "sleep 5 --reruns 2\n");
for (const p of paths) git(["update-index", "--add", "--cacheinfo", `100644,${blob},${p}`]);
const base = git(["commit-tree", "-m", "base", empty]);
const head = git(["commit-tree", "-m", "head", "-p", base, git(["write-tree"])]);
const want = paths.filter((p) => fileKind(p) !== null).sort();
const emitted = git(["diff", "--name-only", "-z", `${base}...${head}`, "--", ...testPathspecs()]).split("\0").filter(Boolean);
const missed = want.filter((p) => !emitted.includes(p));
const extra = emitted.filter((p) => !want.includes(p)).sort();
const fail = (msg, v) => { console.error(msg, v); process.exit(1); };
// The sensor itself, from a subdirectory, under each pathspec variable a caller might have exported.
mkdirSync(`${repo}/sub`);
for (const k of ["GIT_LITERAL_PATHSPECS", "GIT_ICASE_PATHSPECS"]) {
  const env = { ...process.env, [k]: "1" };
  delete env.GITHUB_ACTIONS;
  const found = [...new Set(JSON.parse(execFileSync("node", [sensor, "--base", base, "--head", head, "--format", "json"], { cwd: `${repo}/sub`, encoding: "utf8", env })).findings.map((f) => f.path))].sort();
  if (JSON.stringify(found) !== JSON.stringify(want)) fail(`sensor findings differ from fileKind() under ${k}:`, found.filter((p) => !want.includes(p)).concat(want.filter((p) => !found.includes(p))));
}
if (want.length !== 46) fail("fileKind() accepted", want.length);
if (missed.length) fail("accepted by fileKind() but not emitted by git:", missed);
if (JSON.stringify(extra) !== JSON.stringify(["jest.config.", "test_.py"])) fail("pathspecs wider than expected:", extra);
JS
node "$TMP/pathspec-eq.mjs" "$P" "$REPO_ROOT/$SENSOR" >"$TMP/eq.out" 2>&1 && ok "pathspecs emit every path fileKind() accepts (46 of 65 odd paths), two extra, from a subdirectory and under GIT_LITERAL_PATHSPECS or GIT_ICASE_PATHSPECS" || bad "pathspec equivalence: $(cat "$TMP/eq.out")"

# renames: the new path decides. Into a test path is all added lines; out of one is not read.
N="$TMP/ren"
mkdir -p "$N/tests" "$N/src"
git_n() { git -C "$N" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
git init -q "$N"
awk 'BEGIN { for (i = 0; i < 40; i++) print "const v" i " = " i ";"; print "await sleep(500);" }' >"$N/src/helper.js"
cp "$N/src/helper.js" "$N/tests/leaving.test.js"
git_n add -A && git_n commit -q -m base && git_n branch -q base
git_n mv src/helper.js tests/arriving.test.js && git_n mv tests/leaving.test.js src/left.js
git_n config diff.renames true
git_n commit -q -m renames
out=$(cd "$N" && env -u GITHUB_ACTIONS node "$REPO_ROOT/$SENSOR" --base base --head HEAD --format json 2>&1); rc=$?
node -e '
  const f = JSON.parse(process.argv[1]).findings;
  if (f.length !== 1 || f[0].path !== "tests/arriving.test.js" || f[0].line !== 41) { console.error(f); process.exit(1); }
' "$out" 2>/dev/null && ok "a file renamed into a test path is scanned whole; one renamed out of a test path is not read" || bad "rename handling (rc=$rc): $out"

# a huge diff of other files is never buffered (the 32 MB buffer is cut to 64 KB to keep this fast)
sed 's/^const GIT_MAX_BUFFER = .*/const GIT_MAX_BUFFER = 64 * 1024;/' "$SENSOR" >"$TMP/smallbuf.mjs"
B="$TMP/bigdiff"
mkdir -p "$B/vendor" "$B/tests"
git_b() { git -C "$B" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
git init -q "$B"
git_b commit -q --allow-empty -m base && git_b branch -q base
awk 'BEGIN { for (i = 0; i < 12000; i++) print "vendored line " i " sleep 5" }' >"$B/vendor/big.lock"
git_b add -A && git_b commit -q -m vendored
out=$(cd "$B" && env -u GITHUB_ACTIONS node "$TMP/smallbuf.mjs" --base base --head HEAD 2>&1); rc=$?
[[ $rc -eq 0 && "$out" == *"0 finding(s) in 0 test file(s)"* ]] && ok "a non-test diff larger than the buffer is nothing to scan, not exit 2" || bad "big non-test diff rc=$rc: $out"
awk 'BEGIN { for (i = 0; i < 12000; i++) print "const generated" i " = " i ";" }' >"$B/tests/huge.test.js"
git_b add -A && git_b commit -q -m huge-test
out=$(cd "$B" && env -u GITHUB_ACTIONS node "$TMP/smallbuf.mjs" --base base --head HEAD 2>&1); rc=$?
[[ $rc -eq 2 && "$out" == *"too large to scan"* ]] && ok "a test-file diff larger than the buffer still fails closed (exit 2) and says why" || bad "oversized test diff rc=$rc: $out"

# --- mutation: knock out the skip patterns; the exact-finding check must go red
sed 's/(it|test|describe|context|suite)/(NEVER)/' "$SENSOR" >"$TMP/mutant.mjs"
mj=$(env -u GITHUB_ACTIONS node "$TMP/mutant.mjs" --diff "$MIXED" --format json 2>&1)
node -e '
  const f = JSON.parse(process.argv[1]).findings;
  if (f.length !== 8 || f.some((x) => x.path === "web/app.test.ts" && x.line === 5)) process.exit(1);
' "$mj" && ok "mutation (skip pattern removed) drops the skip finding" || bad "mutation not detected: $mj"

echo
echo "flaky-guard.test.sh: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
