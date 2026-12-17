#!/usr/bin/env bash
# review-findings-lint.test.sh — sensors for the reviewer finding contract (#401)
#
# Fixtures cover: well-formed review, blocker missing trigger, missing class,
# unknown class, unknown kind, rule-candidate without trigger, verdict not last,
# and the pre-existing kind (#758): accepted with trigger and base evidence
# that is a path:line or a commit SHA, rejected without either, rejected for
# `base: n/a` and `base: -`, and accepted when the field lines are nested
# bullets. A later prose sub-bullet does not replace a field already set.
# A path:line needs no file extension (`LICENSE:12`, `Dockerfile:10`); a
# lowercase bare word, a clock time and a URL with a port are not one. A
# finding's parsed fields hold own keys only, so a required field named
# `constructor` is reported when its line is missing.
# Requirable fields and their report wording live in the vocabulary file.
# A malformed vocabulary (a bad `requires` list, a duplicate or non-string
# entry, a non-boolean `blocking`, a non-lowercase kind or class key, a
# blocking kind that does not require `trigger`, missing `fields`/`kinds`/
# `classes`, an unknown `defaultKind`) is a config error (exit 2) whatever
# the review contains, and makes an imported lint() throw. The vocabulary is
# validated once, inside lint(). Prototype keys (`constructor`) are not kinds
# or classes. The playbook and the review protocol keep a real defect
# blocking. One mutation test works on a copy of the linter with the
# `requires` rule removed: the no-trigger and no-base fixtures must both
# stop failing.
set -uo pipefail

export GIT_AUTHOR_NAME="${GIT_AUTHOR_NAME:-gibson-sensor}"
export GIT_AUTHOR_EMAIL="${GIT_AUTHOR_EMAIL:-sensor@gibson.invalid}"
export GIT_COMMITTER_NAME="${GIT_COMMITTER_NAME:-gibson-sensor}"
export GIT_COMMITTER_EMAIL="${GIT_COMMITTER_EMAIL:-sensor@gibson.invalid}"

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
SENSOR="$SCRIPT_DIR/../review-findings-lint.mjs"
CLASSES="$SCRIPT_DIR/../../config/review-finding-classes.v1.json"

PASS=0
FAIL=0
ok()  { echo "  ok   — $1"; PASS=$((PASS + 1)); }
bad() { echo "  FAIL — $1"; FAIL=$((FAIL + 1)); }

command -v node >/dev/null || { echo "review-findings-lint.test.sh: node required"; exit 1; }

ROOT=$(mktemp -d "${TMPDIR:-/tmp}/gibson-review-findings.XXXXXX")
trap 'rm -rf "$ROOT"' EXIT

# expect <name> <fixture-file> <expected-rc> [expected-substring]
expect() {
  local name="$1" file="$2" want_rc="$3" want_text="${4:-}" out rc
  out=$(node "$SENSOR" --file "$file" 2>&1); rc=$?
  if [[ "$rc" -ne "$want_rc" ]]; then
    bad "$name: rc=$rc want $want_rc: $out"
  elif [[ -n "$want_text" && "$out" != *"$want_text"* ]]; then
    bad "$name: output missing '$want_text': $out"
  else
    ok "$name"
  fi
}

cat > "$ROOT/good.md" <<'EOF'
## Review

### Findings
- `a.ts:10` — drops the exit status of the child
  kind: blocker
  class: ignored-error-return
  trigger: child exits 1 => the script still reports success

VERDICT: REQUEST_CHANGES
EOF

cat > "$ROOT/no-trigger.md" <<'EOF'
### Findings
- `a.ts:10` — this could break
  kind: blocker
  class: logic

VERDICT: REQUEST_CHANGES
EOF

cat > "$ROOT/no-trigger-default-kind.md" <<'EOF'
### Findings
- `a.ts:10` — this could break
  class: logic

VERDICT: REQUEST_CHANGES
EOF

cat > "$ROOT/no-class.md" <<'EOF'
### Findings
- `a.ts:10` — nit
  kind: note

VERDICT: APPROVE
EOF

cat > "$ROOT/unknown-class.md" <<'EOF'
### Findings
- `a.ts:10` — nit
  kind: note
  class: vibes

VERDICT: APPROVE
EOF

cat > "$ROOT/unknown-kind.md" <<'EOF'
### Findings
- `a.ts:10` — nit
  kind: showstopper
  class: style
  trigger: x => y

VERDICT: APPROVE
EOF

cat > "$ROOT/rule-candidate.md" <<'EOF'
### Findings
- `a.ts:10` — no linter flags a bare catch here
  kind: rule-candidate
  class: ignored-error-return

VERDICT: APPROVE
EOF

cat > "$ROOT/pre-existing.md" <<'EOF'
### Findings
- `a.ts:10` — bare catch swallows the error; present before this diff
  kind: pre-existing
  class: ignored-error-return
  trigger: fetch rejects => the error is swallowed and the caller sees success
  base: a.ts:10 at the base commit has the same bare catch; the diff does not touch it

VERDICT: APPROVE
EOF

cat > "$ROOT/pre-existing-no-base.md" <<'EOF'
### Findings
- `a.ts:10` — bare catch swallows the error; present before this diff
  kind: pre-existing
  class: ignored-error-return
  trigger: fetch rejects => the error is swallowed and the caller sees success

VERDICT: APPROVE
EOF

cat > "$ROOT/pre-existing-no-trigger.md" <<'EOF'
### Findings
- `a.ts:10` — bare catch swallows the error; present before this diff
  kind: pre-existing
  class: ignored-error-return
  base: a.ts:10 at the base commit has the same bare catch; the diff does not touch it

VERDICT: APPROVE
EOF

cat > "$ROOT/pre-existing-no-trigger-no-base.md" <<'EOF'
### Findings
- `a.ts:10` — bare catch swallows the error; present before this diff
  kind: pre-existing
  class: ignored-error-return

VERDICT: APPROVE
EOF

cat > "$ROOT/pre-existing-empty-base.md" <<'EOF'
### Findings
- `a.ts:10` — bare catch swallows the error; present before this diff
  kind: pre-existing
  class: ignored-error-return
  trigger: fetch rejects => the error is swallowed and the caller sees success
  base:

VERDICT: APPROVE
EOF

cat > "$ROOT/none.md" <<'EOF'
### Findings
- none

VERDICT: APPROVE
EOF

cat > "$ROOT/verdict-not-last.md" <<'EOF'
### Findings
- none

VERDICT: APPROVE
trailing prose
EOF

cat > "$ROOT/no-verdict.md" <<'EOF'
### Findings
- none
EOF

expect "well-formed review passes" "$ROOT/good.md" 0 "clean"
expect "blocker without trigger fails" "$ROOT/no-trigger.md" 1 "blocking finding without trigger"
expect "missing kind is reported" "$ROOT/no-trigger-default-kind.md" 1 "finding without kind"
expect "missing kind is still treated as blocking (no trigger reported)" "$ROOT/no-trigger-default-kind.md" 1 "blocking finding without trigger"
expect "finding without class fails" "$ROOT/no-class.md" 1 "finding without class"
expect "unknown class fails" "$ROOT/unknown-class.md" 1 "unknown class 'vibes'"
expect "unknown kind fails" "$ROOT/unknown-kind.md" 1 "unknown kind 'showstopper'"
expect "rule-candidate needs no trigger" "$ROOT/rule-candidate.md" 0 "clean"
expect "pre-existing with trigger and base evidence passes" "$ROOT/pre-existing.md" 0 "clean"
expect "pre-existing without base evidence fails" "$ROOT/pre-existing-no-base.md" 1 "pre-existing finding without base evidence"
expect "pre-existing with an empty base line fails" "$ROOT/pre-existing-empty-base.md" 1 "pre-existing finding without base evidence"
expect "pre-existing without trigger fails" "$ROOT/pre-existing-no-trigger.md" 1 "pre-existing finding without trigger"
expect "pre-existing with neither line reports the missing base evidence" "$ROOT/pre-existing-no-trigger-no-base.md" 1 "pre-existing finding without base evidence"
expect "pre-existing with neither line reports the missing trigger too" "$ROOT/pre-existing-no-trigger-no-base.md" 1 "pre-existing finding without trigger"
expect "'none' findings list passes" "$ROOT/none.md" 0 "clean"
expect "verdict not last fails" "$ROOT/verdict-not-last.md" 1 "not the final line"
expect "missing verdict fails" "$ROOT/no-verdict.md" 1 "missing VERDICT"

# Entry guard must survive symlinked invocation paths (macOS /var -> /private/var).
ln -s "$ROOT" "$ROOT/../gibson-rfl-link.$$" 2>/dev/null
LINK="$ROOT/../gibson-rfl-link.$$"
out=$(node "$SENSOR" --file "$LINK/no-trigger.md" 2>&1); rc=$?
rm -f "$LINK"
[[ "$rc" -eq 1 ]] && ok "linter runs when the fixture path is a symlink" || bad "symlinked path rc=$rc: $out"

# Unknown flags exit 2 without reading stdin (repo convention).
node "$SENSOR" --definitely-not-a-flag </dev/null >/dev/null 2>&1; rc=$?
[[ "$rc" -eq 2 ]] && ok "unknown flag exits 2" || bad "unknown flag rc=$rc want 2"

# Usage / config errors exit 2.
node "$SENSOR" --file "$ROOT/does-not-exist.md" >/dev/null 2>&1; rc=$?
[[ "$rc" -eq 2 ]] && ok "unreadable input exits 2" || bad "unreadable input rc=$rc want 2"

# Vocabulary errors are config errors: exit 2, reported once, and reported even
# when the review holds no finding of the malformed kind.
vocab_with() { # vocab_with <out-file> <js statement changing v>
  node -e 'const fs=require("fs");const v=JSON.parse(fs.readFileSync(process.argv[1],"utf8"));eval(process.argv[3]);fs.writeFileSync(process.argv[2],JSON.stringify(v));' "$CLASSES" "$1" "$2"
}
expect_vocab_error() { # expect_vocab_error <name> <classes-file> <fixture> <expected-substring>
  local name="$1" classes="$2" file="$3" want_text="$4" out rc n
  out=$(node "$SENSOR" --classes "$classes" --file "$file" 2>&1); rc=$?
  n=$(grep -c -F -- "$want_text" <<<"$out")
  if [[ "$rc" -ne 2 ]]; then bad "$name: rc=$rc want 2: $out"
  elif [[ "$n" -ne 1 ]]; then bad "$name: want '$want_text' once, got $n: $out"
  else ok "$name"; fi
}
cat > "$ROOT/two-pre-existing.md" <<'EOF'
### Findings
- `a.ts:10` — bare catch swallows the error; present before this diff
  kind: pre-existing
  class: ignored-error-return
  trigger: fetch rejects => the error is swallowed and the caller sees success
  base: a.ts:10 at the base commit has the same bare catch; no changed line reaches it
- `b.ts:20` — handle is never closed; present before this diff
  kind: pre-existing
  class: unclosed-resource
  trigger: open succeeds and parse throws => the handle leaks
  base: b.ts:20 at the base commit is identical; no changed line reaches it

VERDICT: APPROVE
EOF
vocab_with "$ROOT/requires-not-array.json" 'v.kinds["pre-existing"].requires="trigger"'
vocab_with "$ROOT/requires-unknown-field.json" 'v.kinds["pre-existing"].requires=["trigger","severity"]'
expect "two well-formed pre-existing findings pass with the shipped vocabulary" "$ROOT/two-pre-existing.md" 0 "clean"
expect_vocab_error "requires that is not a list exits 2 with no finding of that kind" "$ROOT/requires-not-array.json" "$ROOT/none.md" "kind 'pre-existing' has an invalid requires list"
expect_vocab_error "requires that is not a list is reported once for two findings" "$ROOT/requires-not-array.json" "$ROOT/two-pre-existing.md" "kind 'pre-existing' has an invalid requires list"
expect_vocab_error "requires naming an unknown field exits 2 with no finding of that kind" "$ROOT/requires-unknown-field.json" "$ROOT/none.md" "kind 'pre-existing' requires unknown field 'severity'"
expect_vocab_error "requires naming an unknown field is reported once for two findings" "$ROOT/requires-unknown-field.json" "$ROOT/two-pre-existing.md" "kind 'pre-existing' requires unknown field 'severity'"

# The shipped vocabulary keeps pre-existing non-blocking with both required
# fields. The accepting fixture above cannot show this: it carries a trigger.
pre=$(node -e 'const k=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).kinds["pre-existing"];console.log(JSON.stringify([k.blocking,k.requires]))' "$CLASSES" 2>&1)
[[ "$pre" == '[false,["trigger","base"]]' ]] && ok "shipped pre-existing kind is non-blocking and requires trigger and base" \
  || bad "shipped pre-existing kind: $pre"

# The blocking-needs-a-trigger rule is stated once, through `requires`. A
# vocabulary that drops it from a blocking kind is a config error, and the
# shipped blocker reports a missing trigger exactly once.
blk=$(node -e 'const k=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).kinds.blocker;console.log(JSON.stringify([k.blocking,k.requires]))' "$CLASSES" 2>&1)
[[ "$blk" == '[true,["trigger"]]' ]] && ok "shipped blocker kind is blocking and requires trigger" \
  || bad "shipped blocker kind: $blk"
vocab_with "$ROOT/blocker-no-requires.json" 'delete v.kinds.blocker.requires'
expect_vocab_error "blocking kind that does not require trigger exits 2" "$ROOT/blocker-no-requires.json" "$ROOT/none.md" "blocking kind 'blocker' does not require 'trigger'"
out=$(node "$SENSOR" --file "$ROOT/no-trigger.md" 2>&1); rc=$?
n=$(grep -c "without trigger" <<<"$out")
[[ "$rc" -eq 1 && "$n" -eq 1 ]] && ok "blocker reports the missing trigger once" \
  || bad "trigger report count (rc=$rc, count=$n): $out"

# Every other vocabulary error is a config error too: exit 2, never a stack
# trace with exit 1.
vocab_with "$ROOT/no-kinds.json" 'delete v.kinds'
vocab_with "$ROOT/no-classes.json" 'delete v.classes'
vocab_with "$ROOT/no-default-kind.json" 'delete v.defaultKind'
vocab_with "$ROOT/unknown-default-kind.json" 'v.defaultKind="constructor"'
expect_vocab_error "vocabulary without kinds exits 2" "$ROOT/no-kinds.json" "$ROOT/good.md" "the vocabulary has no kinds object"
expect_vocab_error "vocabulary without classes exits 2" "$ROOT/no-classes.json" "$ROOT/good.md" "the vocabulary has no classes object"
expect_vocab_error "vocabulary without defaultKind exits 2" "$ROOT/no-default-kind.json" "$ROOT/no-trigger-default-kind.md" "defaultKind is not a known kind"
expect_vocab_error "defaultKind naming a prototype key exits 2" "$ROOT/unknown-default-kind.json" "$ROOT/none.md" "defaultKind is not a known kind"

# Kind and class keys are matched after the finding's kind is lowercased, so
# a vocabulary keyed "Blocker" would skip the trigger requirement. Reject it.
vocab_with "$ROOT/upper-kind.json" 'const d=v.kinds.blocker; delete v.kinds.blocker; v.kinds.Blocker=d; v.defaultKind="Blocker"'
vocab_with "$ROOT/upper-class.json" 'v.classes.Logic=v.classes.logic; delete v.classes.logic'
vocab_with "$ROOT/blocking-string.json" 'v.kinds.note.blocking="false"'
vocab_with "$ROOT/requires-dup.json" 'v.kinds.blocker.requires=["trigger","trigger"]'
vocab_with "$ROOT/requires-nested.json" 'v.kinds["pre-existing"].requires=[["base"]]'
vocab_with "$ROOT/no-fields.json" 'delete v.fields'
expect_vocab_error "kind key must be lowercase" "$ROOT/upper-kind.json" "$ROOT/none.md" "kind key 'Blocker' is not lowercase"
expect_vocab_error "class key must be lowercase" "$ROOT/upper-class.json" "$ROOT/none.md" "class key 'Logic' is not lowercase"
expect_vocab_error "blocking must be a boolean" "$ROOT/blocking-string.json" "$ROOT/none.md" "kind 'note' blocking is not a boolean"
out=$(node "$SENSOR" --classes "$ROOT/blocking-string.json" --file "$ROOT/none.md" 2>&1); rc=$?
if [[ "$rc" -eq 2 && "$out" != *"does not require"* ]]; then
  ok "a string blocking value is not treated as blocking"
else
  bad "string blocking value (rc=$rc): $out"
fi
expect_vocab_error "duplicate requires entry exits 2" "$ROOT/requires-dup.json" "$ROOT/no-trigger.md" "lists required field 'trigger' more than once"
expect_vocab_error "non-string requires entry exits 2" "$ROOT/requires-nested.json" "$ROOT/none.md" "requires a non-string field"
expect_vocab_error "vocabulary without fields exits 2" "$ROOT/no-fields.json" "$ROOT/good.md" "the vocabulary has no fields object"

# A field that exists only in the vocabulary file is required and parsed.
# That fails if the script still hard-codes the field list.
vocab_with "$ROOT/witness-field.json" 'v.fields.witness={missing:"witness line"}; v.kinds.note.requires=["witness"]'
cat > "$ROOT/note-no-witness.md" <<'EOF'
### Findings
- `a.ts:10` — observation
  kind: note
  class: style

VERDICT: APPROVE
EOF
cat > "$ROOT/note-witness.md" <<'EOF'
### Findings
- `a.ts:10` — observation
  kind: note
  class: style
  witness: the comment on line 4

VERDICT: APPROVE
EOF
out=$(node "$SENSOR" --classes "$ROOT/witness-field.json" --file "$ROOT/note-no-witness.md" 2>&1); rc=$?
if [[ "$rc" -eq 1 && "$out" == *"note finding without witness line"* ]]; then
  ok "a field declared only in the vocabulary is required"
else
  bad "witness field required (rc=$rc): $out"
fi
out=$(node "$SENSOR" --classes "$ROOT/witness-field.json" --file "$ROOT/note-witness.md" 2>&1); rc=$?
if [[ "$rc" -eq 0 && "$out" == *"clean"* ]]; then
  ok "a field declared only in the vocabulary is parsed"
else
  bad "witness field parsed (rc=$rc): $out"
fi

# lint() is the one vocabulary check. main() does not call it again.
vocab_calls=$(grep -c 'validateVocab(' "$SENSOR" || true)
[[ "$vocab_calls" -eq 2 ]] && ok "vocabulary is validated once" \
  || bad "validateVocab( call count $vocab_calls want 2"

# The dispatch prompt and the review protocol keep the blocking rule.
# A pre-existing label is not an exception that drops it.
for doc in "$SCRIPT_DIR/../../playbooks/reviewer.md" "$SCRIPT_DIR/../../docs/review-protocol.md"; do
  doc_name=$(basename "$doc")
  if grep -E -q 'never blocks|one exception|does not block' "$doc"; then
    bad "$doc_name loosens the blocking rule"
  elif ! grep -q 'pre-existing' "$doc" || ! grep -q 'path:line' "$doc"; then
    bad "$doc_name does not state the pre-existing base shape"
  elif ! grep -E -q 'remains a blocker|still blocking' "$doc"; then
    bad "$doc_name lost the blocking rule"
  else
    ok "$doc_name keeps a real defect blocking"
  fi
done

# The old indirection is gone. The name is split so this check can see it.
dead_hook="SENSOR_UNDER_""TEST"
if grep -q "$dead_hook" "$SCRIPT_DIR/review-findings-lint.test.sh"; then
  bad "expect still routes through a sensor override hook"
else
  ok "expect invokes the sensor path directly"
fi

# Prototype keys are not vocabulary entries.
cat > "$ROOT/proto-kind.md" <<'EOF'
### Findings
- `a.ts:10` — this could break
  kind: constructor
  class: logic

VERDICT: REQUEST_CHANGES
EOF
cat > "$ROOT/proto-class.md" <<'EOF'
### Findings
- `a.ts:10` — drops the exit status of the child
  kind: blocker
  class: constructor
  trigger: child exits 1 => the script still reports success

VERDICT: REQUEST_CHANGES
EOF
expect "kind naming a prototype key is unknown" "$ROOT/proto-kind.md" 1 "unknown kind 'constructor'"
expect "class naming a prototype key is unknown" "$ROOT/proto-class.md" 1 "unknown class 'constructor'"

# A finding's parsed fields hold own keys only. `constructor` is a legal
# lowercase field name, and every object inherits a `constructor` function
# whose length is 1: read through the prototype, a missing line looks present
# and a supplied line is never stored.
vocab_with "$ROOT/proto-field.json" 'v.fields.constructor={missing:"constructor line"}; v.kinds.note.requires=["constructor"]'
vocab_with "$ROOT/proto-field-evidence.json" 'v.fields.constructor={missing:"constructor line",evidence:"path-line-or-sha"}; v.kinds.note.requires=["constructor"]'
cat > "$ROOT/note-constructor.md" <<'EOF'
### Findings
- `a.ts:10` — observation
  kind: note
  class: style
  constructor: a.ts:10 on the base revision

VERDICT: APPROVE
EOF
cat > "$ROOT/note-constructor-weak.md" <<'EOF'
### Findings
- `a.ts:10` — observation
  kind: note
  class: style
  constructor: n/a

VERDICT: APPROVE
EOF
out=$(node "$SENSOR" --classes "$ROOT/proto-field.json" --file "$ROOT/note-no-witness.md" 2>&1); rc=$?
if [[ "$rc" -eq 1 && "$out" == *"note finding without constructor line"* ]]; then
  ok "a missing required field named constructor is reported"
else
  bad "missing constructor field (rc=$rc): $out"
fi
out=$(node "$SENSOR" --classes "$ROOT/proto-field-evidence.json" --file "$ROOT/note-constructor.md" 2>&1); rc=$?
if [[ "$rc" -eq 0 && "$out" == *"clean"* ]]; then
  ok "a supplied field named constructor is stored and checked"
else
  bad "supplied constructor field (rc=$rc): $out"
fi
out=$(node "$SENSOR" --classes "$ROOT/proto-field-evidence.json" --file "$ROOT/note-constructor-weak.md" 2>&1); rc=$?
if [[ "$rc" -eq 1 && "$out" == *"note finding constructor line is not a path:line or commit SHA"* ]]; then
  ok "a field named constructor is held to its evidence rule"
else
  bad "weak constructor field (rc=$rc): $out"
fi

# The same rule at the parser, for every Object.prototype name. A vocabulary
# cannot declare most of them (field keys are lowercase), but parseFindings is
# exported and takes any field list.
cat > "$ROOT/parse-proto.mjs" <<'EOF'
import { pathToFileURL } from "node:url";
const { parseFindings } = await import(pathToFileURL(process.argv[2]).href);
const names = ["constructor", "toString", "valueOf", "hasOwnProperty", "__proto__"];
const absent = parseFindings("### Findings\n- a.ts:10 observation\n  kind: note\n", names)[0].fields;
const body = ["### Findings", "- a.ts:10 observation", ...names.map((n) => `  ${n}: value-${n}`)].join("\n");
const present = parseFindings(body, names)[0].fields;
const wrong = [];
for (const n of names) {
  if (Object.hasOwn(absent, n) || absent[n] !== undefined) wrong.push(`absent ${n} reads as present`);
  if (!Object.hasOwn(present, n) || present[n] !== `value-${n}`) wrong.push(`supplied ${n} is not stored`);
}
console.log(wrong.length ? wrong.join("; ") : "own-keys-only");
EOF
out=$(node "$ROOT/parse-proto.mjs" "$SENSOR" 2>&1)
[[ "$out" == "own-keys-only" ]] && ok "parsed fields do not inherit Object.prototype names" \
  || bad "parsed fields inherit from Object.prototype: $out"

# Field lines written as nested bullets are recognised.
cat > "$ROOT/pre-existing-nested.md" <<'EOF'
### Findings
- `a.ts:10` — bare catch swallows the error; present before this diff
  - kind: pre-existing
  - class: ignored-error-return
  * trigger: fetch rejects => the error is swallowed and the caller sees success
  - base: a.ts:10 at the base commit has the same bare catch; no changed line reaches it

VERDICT: APPROVE
EOF
expect "pre-existing with nested-bullet field lines passes" "$ROOT/pre-existing-nested.md" 0 "clean"

# A later explanatory sub-bullet must not replace a field already set, and a
# capitalised prose label is not a field name. The kind stays blocker, so a
# missing trigger is still reported.
cat > "$ROOT/overwrite-kind.md" <<'EOF'
### Findings
- `a.ts:10` — drops the exit status of the child
  kind: blocker
  class: ignored-error-return
  - Trigger: unclear, see thread
  - Base: see #12
  - kind: note for later

VERDICT: REQUEST_CHANGES
EOF
expect "a later kind sub-bullet does not clear the trigger requirement" "$ROOT/overwrite-kind.md" 1 "blocking finding without trigger"

cat > "$ROOT/overwrite-trigger.md" <<'EOF'
### Findings
- `a.ts:10` — drops the exit status of the child
  kind: blocker
  class: ignored-error-return
  trigger: child exits 1 => the script still reports success
  - trigger:
  - base: n/a

VERDICT: REQUEST_CHANGES
EOF
expect "a later empty or weak sub-bullet does not replace a real trigger" "$ROOT/overwrite-trigger.md" 0 "clean"

cat > "$ROOT/prose-base.md" <<'EOF'
### Findings
- `a.ts:10` — bare catch swallows the error; present before this diff
  kind: pre-existing
  class: ignored-error-return
  trigger: fetch rejects => the error is swallowed and the caller sees success
  - Base: see #12

VERDICT: APPROVE
EOF
out=$(node "$SENSOR" --file "$ROOT/prose-base.md" 2>&1); rc=$?
if [[ "$rc" -eq 1 && "$out" == *"without base evidence"* && "$out" != *"path:line"* ]]; then
  ok "a capitalised Base sub-bullet is not base evidence"
else
  bad "capitalised Base sub-bullet (rc=$rc): $out"
fi

cat > "$ROOT/keep-base.md" <<'EOF'
### Findings
- `a.ts:10` — bare catch swallows the error; present before this diff
  kind: pre-existing
  class: ignored-error-return
  trigger: fetch rejects => the error is swallowed and the caller sees success
  base: a.ts:10 at the base commit has the same bare catch; no changed line reaches it
  - base: n/a

VERDICT: APPROVE
EOF
expect "a later base sub-bullet does not replace real base evidence" "$ROOT/keep-base.md" 0 "clean"

# base: is not a presence check. n/a and a dash fail; a commit SHA passes.
cat > "$ROOT/base-na.md" <<'EOF'
### Findings
- `a.ts:10` — bare catch swallows the error; present before this diff
  kind: pre-existing
  class: ignored-error-return
  trigger: fetch rejects => the error is swallowed and the caller sees success
  base: n/a

VERDICT: APPROVE
EOF
cat > "$ROOT/base-dash.md" <<'EOF'
### Findings
- `a.ts:10` — bare catch swallows the error; present before this diff
  kind: pre-existing
  class: ignored-error-return
  trigger: fetch rejects => the error is swallowed and the caller sees success
  base: -

VERDICT: APPROVE
EOF
cat > "$ROOT/base-sha.md" <<'EOF'
### Findings
- `a.ts:10` — bare catch swallows the error; present before this diff
  kind: pre-existing
  class: ignored-error-return
  trigger: fetch rejects => the error is swallowed and the caller sees success
  base: 3ecd7448ccee4255740f0909c861e3ef9c616a5b on the base revision; no changed line reaches it

VERDICT: APPROVE
EOF
cat > "$ROOT/base-issue.md" <<'EOF'
### Findings
- `a.ts:10` — bare catch swallows the error; present before this diff
  kind: pre-existing
  class: ignored-error-return
  trigger: fetch rejects => the error is swallowed and the caller sees success
  base: see #1234567

VERDICT: APPROVE
EOF
expect "pre-existing base n/a fails" "$ROOT/base-na.md" 1 "base evidence is not a path:line or commit SHA"
expect "pre-existing base dash fails" "$ROOT/base-dash.md" 1 "base evidence is not a path:line or commit SHA"
expect "pre-existing base issue number fails" "$ROOT/base-issue.md" 1 "base evidence is not a path:line or commit SHA"
expect "pre-existing base commit SHA passes" "$ROOT/base-sha.md" 0 "clean"

# A path:line needs no file extension. An extensionless name counts when it
# has a slash or starts with a capital letter. A lowercase bare word, a clock
# time, a URL with a port, and a path with no line number are still not
# locators.
base_case() { # base_case <slug> <expected-rc> <base value>
  local slug="$1" want_rc="$2" value="$3"
  cat > "$ROOT/base-case-$slug.md" <<EOF
### Findings
- a.ts:10 bare catch swallows the error; present before this diff
  kind: pre-existing
  class: ignored-error-return
  trigger: fetch rejects => the error is swallowed and the caller sees success
  base: $value

VERDICT: APPROVE
EOF
  if [[ "$want_rc" -eq 0 ]]; then
    expect "pre-existing base '$value' passes" "$ROOT/base-case-$slug.md" 0 "clean"
  else
    expect "pre-existing base '$value' fails" "$ROOT/base-case-$slug.md" 1 "base evidence is not a path:line or commit SHA"
  fi
}
base_case license 0 'LICENSE:12'
base_case dockerfile 0 'Dockerfile:10 at the base commit; no changed line reaches it'
base_case makefile 0 'Makefile:3'
base_case quoted 0 'see `Dockerfile:10` on the base revision'
base_case nested 0 'docs/LICENSE:4'
base_case dot-slash 0 './justfile:3'
base_case no-line 1 'LICENSE'
base_case empty-line 1 'Dockerfile:'
base_case spaced-line 1 'Dockerfile: 10'
base_case word-line 1 'Dockerfile:ten'
base_case bare-word 1 'word:12'
base_case prose-label 1 'see line:12 of the old file'
base_case clock 1 'seen at 10:30'
base_case url 1 'https://example.com:8080'
base_case host-port 1 'localhost:8080'

# An imported lint() fails closed on a bad vocabulary instead of dropping the
# requirement.
cat > "$ROOT/import-lint.mjs" <<'EOF'
import { readFileSync } from "node:fs";
import { pathToFileURL } from "node:url";
const [sensor, vocabPath, bodyPath] = process.argv.slice(2);
const { lint } = await import(pathToFileURL(sensor).href);
try {
  lint(readFileSync(bodyPath, "utf8"), JSON.parse(readFileSync(vocabPath, "utf8")));
  console.log("returned");
} catch (e) {
  console.log("threw: " + e.message);
}
EOF
for bad_vocab in requires-not-array requires-unknown-field blocker-no-requires; do
  out=$(node "$ROOT/import-lint.mjs" "$SENSOR" "$ROOT/$bad_vocab.json" "$ROOT/pre-existing-no-base.md" 2>&1)
  [[ "$out" == "threw: invalid review-finding vocabulary:"* ]] && ok "imported lint() throws on $bad_vocab vocabulary" \
    || bad "imported lint() with $bad_vocab: $out"
done

# The shipped vocabulary carries every seeded class (#401 contract).
seeded_missing=""
for c in ignored-error-return unclosed-resource style speculative-no-trigger logic concurrency security contract-coverage test-integrity other; do
  grep -q "\"$c\"" "$CLASSES" || seeded_missing="$seeded_missing $c"
done
[[ -z "$seeded_missing" ]] && ok "vocabulary seeds all required classes" || bad "vocabulary missing:$seeded_missing"

# Mutation: with the `requires` rule removed, the blocker fixture with no
# trigger and the pre-existing fixture with no base evidence must both stop
# failing. If either still fails, the sensors above prove nothing.
MUT="$ROOT/mutant"
mkdir -p "$MUT/scripts/lib" "$MUT/config"
cp "$CLASSES" "$MUT/config/"
cp "$SCRIPT_DIR/../lib/args.mjs" "$MUT/scripts/lib/"
sed 's/const required = def?.requires ?? \[\];/const required = [];/' "$SENSOR" > "$MUT/scripts/review-findings-lint.mjs"
if cmp -s "$SENSOR" "$MUT/scripts/review-findings-lint.mjs"; then
  bad "requires mutation did not apply (requires loop line changed?)"
else
  out=$(node "$MUT/scripts/review-findings-lint.mjs" --file "$ROOT/no-trigger.md" 2>&1); rc=$?
  [[ "$rc" -eq 0 && "$out" == *"clean"* ]] && ok "mutation (requires rule removed) is caught by the no-trigger fixture" \
    || bad "requires mutant did not report clean on no-trigger (rc=$rc): $out"
  out=$(node "$MUT/scripts/review-findings-lint.mjs" --file "$ROOT/pre-existing-no-base.md" 2>&1); rc=$?
  [[ "$rc" -eq 0 && "$out" == *"clean"* ]] && ok "mutation (requires rule removed) is caught by the no-base fixture" \
    || bad "requires mutant did not report clean on no-base (rc=$rc): $out"
fi

echo
echo "review-findings-lint.test.sh: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
