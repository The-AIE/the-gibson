#!/usr/bin/env bash
# pr-review-evidence.test.sh — Law 5 on the interactive path (#308).
# Every case asserts the REASON TOKEN, not just pass/fail (spec review: a
# boolean cannot prove the diagnostic). Fixtures load through the SAME code
# path as production (--fixture swaps only the transport), and the shipped
# config/review-evidence.v1.json is used unless a case is about config faults.
# The workflow's shell steps are extracted and EXECUTED with gh stubbed,
# under `bash -e` — the same shell Actions uses for a `run:` step (`bash -e {0}`).
set -uo pipefail
# #467: claim.sh refuses an unvendored reservation; tests claim as claude.
export GIBSON_AGENT_VENDOR="${GIBSON_AGENT_VENDOR:-claude}"

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/../.." && pwd)
EVAL="$REPO_ROOT/scripts/pr-review-evidence.mjs"
CFG="$REPO_ROOT/config/review-evidence.v1.json"
WF="$REPO_ROOT/.github/workflows/pr-review-evidence.yml"

PASS=0; FAIL=0
ok()  { echo "  ok   — $1"; PASS=$((PASS + 1)); }
bad() { echo "  FAIL — $1"; FAIL=$((FAIL + 1)); }
command -v node >/dev/null || { echo "pr-review-evidence.test.sh: node required"; exit 1; }
ROOT=$(mktemp -d "${TMPDIR:-/tmp}/gibson-revev.XXXXXX")
trap 'rm -rf "$ROOT"' EXIT
mkdir -p "$ROOT/bin"

HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
PREV=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
GROK='aie-agent-lanes-grok[bot]'; MINI='aie-agent-lanes-mini[bot]'; DEVIN='devin-ai-integration[bot]'; CR='coderabbitai[bot]'; OWNER=mrhinkle
CODEX='chatgpt-codex-connector[bot]'; CODEX_APP=chatgpt-codex-connector; CODEX_APPID=1144995   # #470 / D-019: Codex's reviewer identity (not the Mini author App)
MINI_SHA1=5ced13878f802c5810bdf098b954e0759cb659e5
MINI_SHA2=a36c6272560b785307c3b47d3f69e6be81ec2979

# ---- fixture builders --------------------------------------------------------
fx_pull() { printf '{"number":1,"state":"open","commits":%s,"head":{"sha":"%s"},"user":{"login":"%s"}}' "$2" "$HEAD" "$OWNER" > "$1/pull.json"; }
fx_new() { d="$ROOT/$1"; mkdir -p "$d"; fx_pull "$d" 0; echo '[]' > "$d/reviews.json"; echo '[]' > "$d/comments.json"; echo '[]' > "$d/commits.json"; echo "$d"; }
# commits: each arg "authorLogin[|committerLogin[|verified[|sha]]]" ("-" = null login; "web-flow" allowed;
# verified defaults to true = GitHub-signed, the only case a login is trusted without attestation;
# sha defaults to the existing c%039d fixture id — explicit SHA is opt-in and does not change other cases)
fx_commits() { d=$1; shift; { printf '['; sep=""; i=0; for spec in "$@"; do IFS='|' read -r a c v sha <<< "$spec"; [ -z "$c" ] && c=$a; [ -z "$v" ] && v=true; i=$((i+1))
  al='null'; [ "$a" != "-" ] && al="{\"login\":\"$a\"}"; cl='null'; [ "$c" != "-" ] && cl="{\"login\":\"$c\"}"
  if [ -n "${sha:-}" ]; then csha=$sha; else csha=$(printf 'c%039d' "$i"); fi
  printf '%s{"sha":"%s","author":%s,"committer":%s,"commit":{"verification":{"verified":%s,"reason":"fixture"},"author":{"email":"x@example.invalid"},"committer":{"email":"x@example.invalid"}}}' "$sep" "$csha" "$al" "$cl" "$v"; sep=","; done; printf ']'; } > "$d/commits.json"; fx_pull "$d" "$#"; }
# reviews: each arg "login|type|STATE|commit|id|ts"
fx_reviews() { d=$1; shift; { printf '['; sep=""; for spec in "$@"; do IFS='|' read -r l t s c id ts <<< "$spec"
  printf '%s{"id":%s,"user":{"login":"%s","type":"%s"},"state":"%s","commit_id":"%s","submitted_at":"%s","performed_via_github_app":null}' "$sep" "$id" "$l" "$t" "$s" "$c" "$ts"; sep=","; done; printf ']'; } > "$d/reviews.json"; }
# comments: each arg "login|assoc|appSlug|appId|id|ts|body[|editor]"  (appSlug "-" = performed_via_github_app null; editor = login of last editor)
fx_comments() { d=$1; shift; { printf '['; sep=""; for spec in "$@"; do IFS='|' read -r l assoc slug appid id ts body editor <<< "$spec"
  app='null'; [ "$slug" != "-" ] && app="{\"slug\":\"$slug\",\"id\":$appid}"; ed=''; [ -n "${editor:-}" ] && ed=",\"editor\":\"$editor\""
  printf '%s{"id":%s,"user":{"login":"%s","type":"Bot"},"author_association":"%s","performed_via_github_app":%s,"created_at":"%s","body":"%s"%s}' "$sep" "$id" "$l" "$assoc" "$app" "$ts" "$body" "$ed"; sep=","; done; printf ']'; } > "$d/comments.json"; }
# files: PR file list (filename only). Absent = unknown list = strict + owner-required (fail closed).
fx_files() { d=$1; shift; { printf '['; sep=""; for f in "$@"; do printf '%s{"filename":"%s"}' "$sep" "$f"; sep=","; done; printf ']'; } > "$d/files.json"; }
fx_timeline() { printf '[{"event":"base_ref_changed","created_at":"%s"}]' "$2" > "$1/timeline.json"; }
receipt() { printf '<!-- review-evidence:v1\\nhead-sha: %s\\nresult: %s\\n-->' "$1" "$2"; }
attest()  { printf '<!-- owner-review-attestation:v1\\nhead-sha: %s\\nauthor-vendor: %s\\n-->' "$1" "$2"; }

# run DIR [cfg] -> sets OUT RC REASON STATE
run() { OUT=$(node "$EVAL" --repo x/y --pr 1 --expected-head "$HEAD" --fixture "$1" --config "${2:-$CFG}" 2>"$ROOT/err"); RC=$?
  REASON=$(printf '%s' "$OUT" | sed -nE 's/.*"reason":"([^"]+)".*/\1/p'); STATE=$(printf '%s' "$OUT" | sed -nE 's/.*"state":"([^"]+)".*/\1/p'); }
expect() { # expect NAME DIR reason state rc [cfg]
  run "$2" "${6:-}"; if [ "$REASON" = "$3" ] && [ "$STATE" = "$4" ] && [ "$RC" -eq "$5" ]; then ok "$1 → $3/$4/rc=$5"; else bad "$1: want $3/$4/rc=$5 got ${REASON:-?}/${STATE:-?}/rc=$RC: $OUT $(cat "$ROOT/err")"; fi; }
av_json() { printf '%s' "$OUT" | node -e 'let s="";process.stdin.on("data",d=>s+=d);process.stdin.on("end",()=>{try{process.stdout.write(JSON.stringify(JSON.parse(s).authorVendors||[]))}catch{process.stdout.write("[]")}})'; }
expect_av() { # expect_av NAME '["codex"]'  — set-equality on last run's authorVendors
  got=$(av_json); want=$2
  if node -e 'const g=JSON.parse(process.argv[1]).slice().sort().join(","); const w=JSON.parse(process.argv[2]).slice().sort().join(","); process.exit(g===w?0:1)' "$got" "$want"; then ok "$1 authorVendors=$want"; else bad "$1 authorVendors: want $want got $got: $OUT"; fi; }
expect_detail() { # expect_detail NAME needle
  printf '%s' "$OUT" | grep -F -- "$2" >/dev/null && ok "$1 detail has $2" || bad "$1 detail missing $2: $OUT"; }
set_commit_sha() { node -e 'const fs=require("fs"); const p=process.argv[1]; const v=process.argv[2]; const j=JSON.parse(fs.readFileSync(p,"utf8")); if(v==="DELETE") delete j[0].sha; else if(v==="NUM") j[0].sha=12345; else if(v==="OBJ") j[0].sha={slice:true}; else j[0].sha=v; fs.writeFileSync(p, JSON.stringify(j));' "$1" "$2"; }

echo "# CLI contract (CONVENTIONS 2.1)"
node "$EVAL" --definitely-not-a-flag >/dev/null 2>&1; [ $? -eq 2 ] && ok "unknown flag exits 2" || bad "unknown flag did not exit 2"
node "$EVAL" --repo x/y --pr 1 >/dev/null 2>&1; [ $? -eq 2 ] && ok "missing --expected-head exits 2" || bad "missing required flag did not exit 2"
node "$EVAL" --repo >/dev/null 2>&1; [ $? -eq 2 ] && ok "flag without value exits 2" || bad "flag without value did not exit 2"
node "$EVAL" --repo x/y --sweep --pr 1 >/dev/null 2>&1; [ $? -eq 2 ] && ok "--sweep rejects --pr" || bad "--sweep with --pr did not exit 2"

echo "# AC2 — evaluator scenarios against the SHIPPED config"
d=$(fx_new a); fx_commits "$d" "$GROK"; fx_reviews "$d" "$GROK|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(a) grok commits + grok APPROVE" "$d" same-vendor-reviewer failure 1
d=$(fx_new b); fx_commits "$d" "$DEVIN"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(b) devin commits + devin APPROVE" "$d" same-vendor-reviewer failure 1
d=$(fx_new c); fx_commits "$d" "$GROK" "$DEVIN"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(c) mixed grok+devin commits + devin APPROVE" "$d" same-vendor-reviewer failure 1
d=$(fx_new d); fx_files "$d" src/app.ts; fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(d) grok commits + devin APPROVE" "$d" pass success 0
d=$(fx_new e); fx_commits "$d" "$GROK"
expect "(e) no reviews" "$d" no-receipt-at-head pending 0
d=$(fx_new f); fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$PREV|1|2026-09-04T10:00:00Z"
expect "(f) APPROVE at previous head only" "$d" stale-head-only pending 0
d=$(fx_new g); fx_commits "$d" "$OWNER"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(g) owner commits, no attestation, devin APPROVE" "$d" identity-unresolved failure 1
d=$(fx_new h); fx_commits "$d" "$OWNER"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" claude)"
expect "(h) owner commits + attestation claude + devin APPROVE" "$d" pass success 0
d=$(fx_new h2); fx_commits "$d" "$OWNER"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" devin)"
expect "(h2) attestation names the reviewer's vendor → same-vendor" "$d" same-vendor-reviewer failure 1
d=$(fx_new i); fx_commits "$d" "$OWNER"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$PREV" claude)"
expect "(i) attestation at previous head" "$d" identity-unresolved failure 1
d=$(fx_new i2); fx_commits "$d" "$OWNER"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|NONE|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" claude)"
expect "(i2) attestation from a non-member association" "$d" identity-unresolved failure 1
d=$(fx_new i3); fx_commits "$d" "$OWNER"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$GROK|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" claude)"
expect "(i3) attestation from a non-owner login" "$d" identity-unresolved failure 1
d=$(fx_new j); fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z" "$DEVIN|Bot|CHANGES_REQUESTED|$HEAD|2|2026-09-04T11:00:00Z"
expect "(j) devin APPROVE then CHANGES_REQUESTED" "$d" changes-requested failure 1
d=$(fx_new k); fx_files "$d" src/app.ts; fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|CHANGES_REQUESTED|$HEAD|1|2026-09-04T10:00:00Z" "$DEVIN|Bot|APPROVED|$HEAD|2|2026-09-04T11:00:00Z"
expect "(k) devin CHANGES_REQUESTED then APPROVE" "$d" pass success 0
d=$(fx_new l); fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$CR|NONE|coderabbitai|347564|7|2026-09-04T12:00:00Z|$(receipt "$HEAD" fail)"
expect "(l) fail receipt beside another identity's APPROVE" "$d" changes-requested failure 1
d=$(fx_new m); fx_files "$d" src/app.ts; fx_commits "$d" "$GROK"; fx_comments "$d" "$DEVIN|NONE|devin-ai-integration|811515|7|2026-09-04T12:00:00Z|$(receipt "$HEAD" pass)"
expect "(m) app receipt pass, no formal review" "$d" pass success 0
d=$(fx_new n1); fx_commits "$d" "$GROK"; fx_reviews "$d" "some-human|User|APPROVED|$HEAD|1|2026-09-04T10:00:00Z" "$DEVIN|User|APPROVED|$HEAD|2|2026-09-04T10:00:00Z"
expect "(n1) human APPROVE, and a listed login with user.type User" "$d" no-receipt-at-head pending 0
d=$(fx_new n2); fx_commits "$d" "$GROK"; fx_reviews "$d" "some-other-app[bot]|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(n2) unlisted App APPROVE only" "$d" no-receipt-at-head pending 0
d=$(fx_new n3); fx_commits "$d" "$GROK"; fx_comments "$d" "$DEVIN|NONE|-|0|7|2026-09-04T12:00:00Z|$(receipt "$HEAD" pass)"
expect "(n3) receipt with performed_via_github_app null" "$d" no-receipt-at-head pending 0
d=$(fx_new n4); fx_commits "$d" "$GROK"; fx_comments "$d" "$DEVIN|NONE|devin-ai-integration|999|7|2026-09-04T12:00:00Z|$(receipt "$HEAD" pass)"
expect "(n4) receipt with wrong app id" "$d" no-receipt-at-head pending 0
d=$(fx_new o); fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|DISMISSED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(o) DISMISSED only" "$d" no-receipt-at-head pending 0
d=$(fx_new p); fx_commits "$d" "$GROK"; fx_reviews "$d" "$MINI|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(p) Mini APPROVE is ignored because it is author-only" "$d" no-receipt-at-head pending 0
d=$(fx_new q); fx_files "$d" src/app.ts; fx_commits "$d" "$MINI|$MINI|true|$MINI_SHA1"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(q) allowed Mini SHA is Codex-attributed" "$d" pass success 0
expect_av "(q)" '["codex"]'
d=$(fx_new r); fx_commits "$d" "stranger"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(r) unlisted author login" "$d" identity-unresolved failure 1
d=$(fx_new s); fx_files "$d" src/app.ts; fx_commits "$d" "$GROK|web-flow"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(s) GitHub-signed web-flow committer is ignored" "$d" pass success 0
d=$(fx_new t); fx_commits "$d" "$GROK|-"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(t) committer with no resolvable login" "$d" identity-unresolved failure 1
d=$(fx_new u); fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; printf '{"number":1,"commits":1,"head":{"sha":"%s"},"user":{"login":"x"}}' "$PREV" > "$d/pull.json"
expect "(u) PR head moved since the event" "$d" head-moved failure 1
d=$(fx_new v); fx_commits "$d" "$OWNER"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" human)"
expect "(v) owner attests 'human' (wrote it himself) + devin APPROVE" "$d" pass success 0

echo "# Codex round 1 — five false-success paths, each closed"
d=$(fx_new w1); fx_commits "$d" "$GROK|$GROK|false"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(w1) UNVERIFIED lane-bot commit resolves to its vendor even with an unknown file list (D-014; lane-bot logins are App identities, see cg10/cg11 for unlisted logins)" "$d" pass success 0
d=$(fx_new w2); fx_commits "$d" "$GROK|$GROK|false"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" grok)"
expect "(w2) unverified grok commit + owner attests grok + devin APPROVE" "$d" pass success 0
d=$(fx_new w3); fx_commits "$d" "$GROK|$GROK|false"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" devin)"
expect "(w3) forged grok login on a devin commit: attestation names devin → same-vendor" "$d" same-vendor-reviewer failure 1
d=$(fx_new w4); fx_commits "$d" "$DEVIN|web-flow|false"; fx_reviews "$d" "$GROK|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(w4) forged web-flow committer (unverified) is not ignored" "$d" identity-unresolved failure 1
d=$(fx_new w6); fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; printf '[{"number":1,"state":"open","head":{"sha":"%s"}},{"number":2,"state":"open","head":{"sha":"%s"}}]' "$HEAD" "$HEAD" > "$d/pulls-for-head.json"
expect "(w6) head shared by two open PRs" "$d" ambiguous-head failure 1
d=$(fx_new w7); fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; printf '[{"number":2,"state":"open","head":{"sha":"%s"}},{"number":1,"state":"closed","head":{"sha":"%s"}}]' "$HEAD" "$HEAD" > "$d/pulls-for-head.json"
expect "(w7) head belongs to a different open PR" "$d" ambiguous-head failure 1
d=$(fx_new w7f); fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; printf '[]' > "$d/pulls-for-head.json"
expect "(w7f) fork head: empty pulls listing, PR's own head matches → evaluated as sole owner (#455)" "$d" pass success 0
d=$(fx_new w7g); fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; printf '[]' > "$d/pulls-for-head.json"; printf '{"number":1,"state":"open","commits":1,"head":{"sha":"%s"},"user":{"login":"%s"}}' "$PREV" "$OWNER" > "$d/pull.json"
expect "(w7g) empty pulls listing and the PR's own record names another head → head-moved, never a verdict" "$d" head-moved failure 1
d=$(fx_new w7h); fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; printf '[{"number":9,"state":"closed","head":{"sha":"%s"}}]' "$HEAD" > "$d/pulls-for-head.json"
expect "(w7h) non-empty listing that does not name this PR (only a closed sibling) stays ambiguous; no fork promotion" "$d" ambiguous-head failure 1
d=$(fx_new w8); fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_pull "$d" 3
expect "(w8) PR declares more commits than the API returned (250 cap)" "$d" api-error failure 1
d=$(fx_new w9); fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|CHANGES_REQUESTED|$HEAD|9|2026-09-04T10:00:00Z"; fx_comments "$d" "$DEVIN|NONE|devin-ai-integration|811515|99999|2026-09-04T10:00:00Z|$(receipt "$HEAD" pass)"
expect "(w9) same-second pass comment vs CHANGES_REQUESTED review: fail dominates" "$d" changes-requested failure 1

echo "# Codex round 2 — four more paths, each closed"
d=$(fx_new x1); fx_commits "$d" "$GROK|$GROK|false" "$DEVIN|$DEVIN|false"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" grok)"
expect "(x1) mixed UNSIGNED grok+devin, attestation grok, devin APPROVE: attestation unions, never launders" "$d" same-vendor-reviewer failure 1
d=$(fx_new x2); fx_commits "$d" "$GROK|$GROK|false" "$DEVIN|$DEVIN|false"; fx_reviews "$d" "$CR|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" 'grok, devin')"
expect "(x2) attestation lists both vendors; a third vendor (coderabbit) reviews" "$d" pass success 0
d=$(fx_new x3); fx_commits "$d" "$OWNER"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" 'claude,bogus')"
expect "(x3) attestation list with an unknown vendor is ignored whole" "$d" identity-unresolved failure 1
d=$(fx_new x4); fx_files "$d" src/app.ts; fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; printf '[{"number":1,"state":"open","head":{"sha":"%s"}},{"number":2,"state":"open","head":{"sha":"%s"}}]' "$HEAD" "$PREV" > "$d/pulls-for-head.json"
expect "(x4) a stacked PR merely CONTAINING this head is not a sibling" "$d" pass success 0
d=$(fx_new x5); fx_files "$d" src/app.ts; fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; printf '[{"number":1,"state":"open","head":{"sha":"%s"}},{"number":2,"state":"closed","head":{"sha":"%s"}}]' "$HEAD" "$HEAD" > "$d/pulls-for-head.json"
expect "(x5) sibling with the same head has closed → unambiguous again" "$d" pass success 0

echo "# Codex round 4 — comment mutation, dismissal resurrection, base retarget"
d=$(fx_new y1); fx_commits "$d" "$OWNER"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" claude)|$GROK"
expect "(y1) owner attestation EDITED by another writer is ignored" "$d" identity-unresolved failure 1
d=$(fx_new y2); fx_commits "$d" "$OWNER"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" claude)|$OWNER"
expect "(y2) owner attestation edited by the owner still counts" "$d" pass success 0
d=$(fx_new y3); fx_commits "$d" "$GROK"; fx_comments "$d" "$DEVIN|NONE|devin-ai-integration|811515|7|2026-09-04T12:00:00Z|$(receipt "$HEAD" pass)|$OWNER"
expect "(y3) app receipt edited by a human is ignored" "$d" no-receipt-at-head pending 0
d=$(fx_new y4); fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z" "$DEVIN|Bot|CHANGES_REQUESTED|$HEAD|2|2026-09-04T11:00:00Z" "$DEVIN|Bot|DISMISSED|$HEAD|3|2026-09-04T12:00:00Z"
expect "(y4) APPROVE, CHANGES_REQUESTED, then a dismissal: nothing resurrects the approve" "$d" no-receipt-at-head pending 0
d=$(fx_new y5); fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_timeline "$d" "2026-09-04T11:00:00Z"
expect "(y5) base retargeted AFTER the approve → stale-base" "$d" stale-base pending 0
d=$(fx_new y6); fx_files "$d" src/app.ts; fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T12:00:00Z"; fx_timeline "$d" "2026-09-04T11:00:00Z"
expect "(y6) approve AFTER the retarget → pass" "$d" pass success 0

echo "# Codex round 5 — edit/delete tombstones, equal-second retarget, attestation order, nullable editor"
d=$(fx_new z1); fx_commits "$d" "$GROK"; fx_comments "$d" "$DEVIN|NONE|devin-ai-integration|811515|7|2026-09-04T12:00:00Z|$(receipt "$HEAD" pass)"; printf '[{"event":"comment_deleted","created_at":"2026-09-04T13:00:00Z"}]' > "$d/timeline.json"
expect "(z1) a comment deleted AFTER the newest pass voids it (a deleted fail is invisible to REST)" "$d" evidence-deleted pending 0
d=$(fx_new z2); fx_files "$d" src/app.ts; fx_commits "$d" "$GROK"; fx_comments "$d" "$DEVIN|NONE|devin-ai-integration|811515|7|2026-09-04T12:00:00Z|$(receipt "$HEAD" pass)"; printf '[{"event":"comment_deleted","created_at":"2026-09-04T11:00:00Z"}]' > "$d/timeline.json"
expect "(z2) a comment deleted BEFORE the pass does not void it" "$d" pass success 0
d=$(fx_new z3); fx_commits "$d" "$GROK"; fx_comments "$d" "$DEVIN|NONE|devin-ai-integration|811515|7|2026-09-04T12:00:00Z|$(receipt "$HEAD" pass)|$DEVIN"
expect "(z3) an App receipt edited even by its own login is void" "$d" no-receipt-at-head pending 0
d=$(fx_new z4); fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T11:00:00Z"; fx_timeline "$d" "2026-09-04T11:00:00Z"
expect "(z4) retarget in the SAME second as the approve → stale-base" "$d" stale-base pending 0
d=$(fx_new z5); fx_commits "$d" "$OWNER"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T12:00:00Z"
printf '[{"id":5,"user":{"login":"%s","type":"User"},"author_association":"MEMBER","performed_via_github_app":null,"created_at":"2026-09-04T09:00:00Z","updated_at":"2026-09-04T13:00:00Z","body":"%s"},{"id":6,"user":{"login":"%s","type":"User"},"author_association":"MEMBER","performed_via_github_app":null,"created_at":"2026-09-04T10:00:00Z","updated_at":"2026-09-04T10:00:00Z","body":"%s"}]' "$OWNER" "$(attest "$HEAD" claude)" "$OWNER" "$(attest "$HEAD" devin)" > "$d/comments.json"
expect "(z5) older attestation (claude) edited later does not outrank the newer one (devin) → same-vendor" "$d" same-vendor-reviewer failure 1
d=$(fx_new z6); fx_commits "$d" "$OWNER"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T12:00:00Z"
printf '[{"id":5,"user":{"login":"%s","type":"User"},"author_association":"MEMBER","performed_via_github_app":null,"created_at":"2026-09-04T09:00:00Z","edited":true,"body":"%s"}]' "$OWNER" "$(attest "$HEAD" claude)" > "$d/comments.json"
expect "(z6) attestation edited with NO recorded editor → unknown provenance, ignored" "$d" identity-unresolved failure 1

echo "# Codex round 6 — tombstones not absences, same-second dismissal, trigger trust boundary, pending before checkout, publish freshness"
d=$(fx_new q1); fx_commits "$d" "$GROK"; fx_comments "$d" "$DEVIN|NONE|devin-ai-integration|811515|7|2026-09-04T12:00:00Z|$(receipt "$HEAD" pass)" "$DEVIN|NONE|devin-ai-integration|811515|8|2026-09-04T13:00:00Z|$(receipt "$HEAD" fail)|$OWNER"
expect "(q1) newer FAIL receipt edited by a writer is a tombstone: older pass does not resurrect" "$d" no-receipt-at-head pending 0
d=$(fx_new q2); fx_commits "$d" "$OWNER"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T12:00:00Z"
printf '[{"id":5,"user":{"login":"%s","type":"User"},"author_association":"MEMBER","performed_via_github_app":null,"created_at":"2026-09-04T09:00:00Z","body":"%s"},{"id":6,"user":{"login":"%s","type":"User"},"author_association":"MEMBER","performed_via_github_app":null,"created_at":"2026-09-04T10:00:00Z","editor":"%s","body":"%s"}]' "$OWNER" "$(attest "$HEAD" claude)" "$OWNER" "$GROK" "$(attest "$HEAD" devin)" > "$d/comments.json"
expect "(q2) newest attestation (devin) tampered by another writer: older (claude) does NOT fall through" "$d" identity-unresolved failure 1
d=$(fx_new q3); fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|10|2026-09-04T10:00:00Z" "$DEVIN|Bot|CHANGES_REQUESTED|$HEAD|11|2026-09-04T10:00:00Z" "$DEVIN|Bot|DISMISSED|$HEAD|12|2026-09-04T10:00:00Z"
expect "(q3) same-second approve, changes-requested, dismissal: higher review id wins → no evidence" "$d" no-receipt-at-head pending 0
d=$(fx_new q4); fx_files "$d" src/app.ts; fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|CHANGES_REQUESTED|$HEAD|10|2026-09-04T10:00:00Z" "$DEVIN|Bot|APPROVED|$HEAD|11|2026-09-04T10:00:00Z"
expect "(q4) same-second changes-requested then approve (higher id): pass" "$d" pass success 0

echo "# AC3 — config and API faults never yield success"
d=$(fx_new f1); fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "missing config" "$d" config-error failure 1 "$ROOT/does-not-exist.json"
printf '{not json' > "$ROOT/bad.json";            expect "invalid JSON" "$d" config-error failure 1 "$ROOT/bad.json"
node -e 'const c=require(process.argv[1]);c.extra=1;process.stdout.write(JSON.stringify(c))' "$CFG" > "$ROOT/unk.json"; expect "unknown top-level key" "$d" config-error failure 1 "$ROOT/unk.json"
node -e 'const c=require(process.argv[1]);c.identities.find(i=>i.login==="devin-ai-integration[bot]").vendor="unknown";process.stdout.write(JSON.stringify(c))' "$CFG" > "$ROOT/unkv.json"; expect "listed reviewer set to vendor unknown → ineligible" "$d" same-vendor-reviewer failure 1 "$ROOT/unkv.json"
node -e 'const c=require(process.argv[1]);c.identities[2].bogus=1;process.stdout.write(JSON.stringify(c))' "$CFG" > "$ROOT/unki.json"; expect "unknown identity key" "$d" config-error failure 1 "$ROOT/unki.json"
node -e 'const c=require(process.argv[1]);c.identities.push({...c.identities[2]});process.stdout.write(JSON.stringify(c))' "$CFG" > "$ROOT/dup.json"; expect "duplicate login" "$d" config-error failure 1 "$ROOT/dup.json"
rm -f "$d/commits.json";                           expect "missing fixture input (transport error)" "$d" api-error failure 1
printf '#!/bin/sh\necho "stub: boom" >&2; exit 22\n' > "$ROOT/bin/gh"; chmod +x "$ROOT/bin/gh"
OUT=$(PATH="$ROOT/bin:$PATH" node "$EVAL" --repo x/y --pr 1 --expected-head "$HEAD" 2>/dev/null); RC=$?
printf '%s' "$OUT" | grep '"reason":"api-error"' >/dev/null && [ "$RC" -eq 1 ] && ok "gh api non-zero → api-error/failure" || bad "gh failure not api-error: rc=$RC $OUT"
printf '#!/bin/sh\necho "<html>not json"\n' > "$ROOT/bin/gh"; chmod +x "$ROOT/bin/gh"
OUT=$(PATH="$ROOT/bin:$PATH" node "$EVAL" --repo x/y --pr 1 --expected-head "$HEAD" 2>/dev/null); RC=$?
printf '%s' "$OUT" | grep '"reason":"api-error"' >/dev/null && [ "$RC" -eq 1 ] && ok "gh api non-JSON → api-error/failure" || bad "gh non-JSON not api-error: rc=$RC $OUT"
OUT=$(PATH="$ROOT/bin:$PATH" node "$EVAL" --repo x/y --sweep 2>/dev/null); RC=$?
printf '%s' "$OUT" | grep '"reason":"api-error"' >/dev/null && [ "$RC" -eq 1 ] && ok "--sweep: open-PR listing failure → api-error line, exit 1" || bad "sweep listing failure: rc=$RC $OUT"

echo "# AC1 — workflow: sweep design (static + executed steps with gh stubbed)"
[ -f "$WF" ] && ok "workflow file present" || bad "workflow missing"
grep -q '^permissions: {}' "$WF" && ok "workflow-level permissions: {}" || bad "no workflow-level permissions: {}"
grep -q 'gibson:approved-pr-target 308' "$WF" && ok "pull_request_target waiver present" || bad "pull_request_target waiver missing"
grep -q 'gibson:stateful-ci' "$WF" && grep -q 'group: pr-review-evidence-serialized' "$WF" && grep -q 'cancel-in-progress: false' "$WF" && ok "runs serialized repo-wide, never cancelled (stateful-ci)" || bad "concurrency is not a single non-cancelling queue"
grep -q 'cancel-in-progress: true' "$WF" && bad "cancel-in-progress: true present" || ok "no cancel-in-progress: true"
grep -qE 'types: \[.*closed.*\]' "$WF" && ok "closed is a trigger (the closed run is a full sweep of open PRs)" || bad "closed missing from pull_request_target types"
grep -q -- '--sweep' "$WF" && ok "workflow runs the sweep" || bad "workflow does not run --sweep"
pend=$(grep -n 'name: Stamp pending on every open PR head' "$WF" | cut -d: -f1); swp=$(grep -n 'name: Evaluate every open PR' "$WF" | cut -d: -f1); pub=$(grep -n 'name: Publish every head' "$WF" | cut -d: -f1)
[ -n "$pend" ] && [ -n "$swp" ] && [ "$pend" -lt "$swp" ] && ok "pending is stamped BEFORE the sweep" || bad "pending step not before sweep"
[ -n "$pub" ] && [ "$swp" -lt "$pub" ] && ok "publish step after sweep" || bad "publish step order"
sed -n "${pub},$((pub+2))p" "$WF" | grep 'if: always()' >/dev/null && ok "publish step itself runs on always()" || bad "publish step lacks always()"
for step in "$pend" "$swp"; do sed -n "${step},$((step+8))p" "$WF" | grep 'continue-on-error: true' >/dev/null || bad "step at $step not continue-on-error"; done
sed -n "${pend},${swp}p" "$WF" | grep '::notice::' >/dev/null && sed -n "${swp},${pub}p" "$WF" | grep '::notice::' >/dev/null && ok "both continue-on-error steps announce (3.5)" || bad "a continue-on-error step is silent"
n_uses=$(grep -cE '^[[:space:]]*(- )?uses:' "$WF"); [ "$n_uses" -ge 2 ] && ! grep -E '^[[:space:]]*(- )?uses:' "$WF" | grep -vE '@[0-9a-f]{40} # v' >/dev/null && ok "all $n_uses actions SHA-pinned" || bad "unpinned action or none found"
grep -qE 'git (log|fetch|checkout).*(head|HEAD)' "$WF" && bad "workflow touches PR git objects" || ok "no git log / PR checkout in workflow"
grep -qE -- '--jq[[:space:]]+--arg' "$WF" && bad "gh api --jq given jq flags" || ok "no jq flags passed through gh api --jq"

extract() { awk -v s="$1" 'NR>=s && /run: \|/{f=1;next} f && /^      - (name:|uses:|if:)/{exit} f{sub(/^          /,""); print}' "$WF"; }
extract "$pend" > "$ROOT/pending.sh"; extract "$pub" > "$ROOT/publish.sh"
WD="$ROOT/wd"; mkdir -p "$WD"
# gh stub: list open PRs from $GH_LIST (or fail if GH_LIST_FAIL), answer pulls/N
# fingerprint queries with $GH_FP, and answer the live state|merged_at query
# (#482) from $GH_PR_STATES. GH_PR_STATE_FAIL=1 makes that read fail. Capture
# POSTs as "sha state" lines.
cat > "$ROOT/bin/gh" <<'GHSTUB'
#!/bin/sh
case "$*" in
  *"--method POST"*) sha=""; st=""; for a in "$@"; do case "$a" in repos/*/statuses/*) sha=${a##*/};; state=*) st=${a#state=};; esac; done; echo "$sha $st" >> "$GH_LOG" ;;
  *"pulls?state=open"*) [ "${GH_LIST_FAIL:-}" = "1" ] && exit 22; printf '%s\n' "$GH_LIST" ;;
  *"/pulls/"*)
    case "$*" in
      *merged_at*)
        # Live PR state for publish()'s closed/merged skip (#482). Map entries
        # are "N=state|merged_at", space-separated. Unknown numbers are open.
        [ "${GH_PR_STATE_FAIL:-}" = "1" ] && exit 22
        pr=""
        for a in "$@"; do
          case "$a" in
            repos/*/pulls/*) pr=${a##*/} ;;
          esac
        done
        found=""
        for ent in ${GH_PR_STATES:-1=open| 2=open|}; do
          case "$ent" in
            "$pr"=*) found=${ent#*=} ;;
          esac
        done
        if [ -n "$found" ]; then printf '%s' "$found"; else printf '%s' 'open|'; fi
        ;;
      *) printf '%s' "${GH_FP:-unavailable}" ;;
    esac
    ;;
  *) echo "stub: unexpected gh $*" >&2; exit 9 ;;
esac
GHSTUB
chmod +x "$ROOT/bin/gh"
FP='2026-09-04T12:00:00Z|h|b|3|0|2'
H2=cccccccccccccccccccccccccccccccccccccccc
# Callers pass `bash -e` so errexit matches Actions. `set -uo pipefail` inside
# the extracted step does not turn errexit off.
envrun() { ( cd "$WD" && RUNNER_TEMP="$WD" GH_LOG="$ROOT/gh.log" GITHUB_STEP_SUMMARY="$ROOT/summary" GH_REPO=x/y STATUS_CONTEXT=review-evidence TARGET_URL=http://t GH_PR_STATES="${GH_PR_STATES:-1=open| 2=open|}" PATH="$ROOT/bin:$PATH" "$@" ); }
: > "$ROOT/gh.log"; : > "$ROOT/summary"
GH_LIST="$(printf '1 %s\n2 %s\n' "$HEAD" "$H2")" envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD bash -e "$ROOT/pending.sh" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && [ "$(grep -c ' pending$' "$ROOT/gh.log")" -eq 1 ] && grep -q "^$HEAD pending" "$ROOT/gh.log" && [ "$(wc -l < "$WD/heads.txt" | tr -d ' ')" -eq 2 ] && ok "pending step: stamps pending ONLY on the event head (2 heads listed, 1 stamped — churn cap)" || bad "pending step: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log")"
: > "$ROOT/gh.log"; : > "$ROOT/summary"
GH_LIST_FAIL=1 envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD bash -e "$ROOT/pending.sh" >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && grep -q "^1 $HEAD" "$WD/heads.txt" && grep -q 'listing failed' "$ROOT/summary" && ok "pending step: listing fails → nonzero, event head recorded for fail-closed publish" || bad "pending step listing failure: rc=$rc heads=$(cat "$WD/heads.txt")"
# publish: results present
printf '1 %s\n2 %s\n' "$HEAD" "$H2" > "$WD/heads.txt"
printf '{"number":1,"headSha":"%s","state":"success","reason":"pass","description":"pass: devin","fingerprint":"%s"}\n{"number":2,"headSha":"%s","state":"failure","reason":"same-vendor-reviewer","description":"same-vendor-reviewer: grok"}\n' "$HEAD" "$FP" "$H2" > "$WD/results.jsonl"
: > "$ROOT/gh.log"; : > "$ROOT/summary"
GH_FP="$FP" envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD CANCELLED=false bash -e "$ROOT/publish.sh" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && grep -q "^$HEAD success" "$ROOT/gh.log" && grep -q "^$H2 failure" "$ROOT/gh.log" && ok "publish: every sweep line published; job green when the EVENT's PR is not failing" || bad "publish normal: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log")"
: > "$ROOT/gh.log"; GH_FP="$FP" envrun env EVENT_PR_NUMBER=2 EVENT_HEAD_SHA=$H2 CANCELLED=false bash -e "$ROOT/publish.sh" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && grep -q "^$H2 failure" "$ROOT/gh.log" && grep -q "^- PR 2 @ ${H2:0:7}: \`failure\`" "$ROOT/summary" && ok "publish: job stays GREEN when the EVENT's PR failed closed — the verdict is published, not a crash (L-087/L-092)" || bad "publish event-fail: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log")"
: > "$ROOT/gh.log"; GH_FP="$FP" envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD CANCELLED=true bash -e "$ROOT/publish.sh" >/dev/null 2>&1
[ "$(grep -c ' pending$' "$ROOT/gh.log")" -eq 2 ] && ok "publish: cancelled → every head pending (supersession is not a verdict)" || bad "publish cancelled: $(tr '\n' ' ' < "$ROOT/gh.log")"
# publish: sweep produced nothing
rm -f "$WD/results.jsonl"; : > "$ROOT/gh.log"; : > "$ROOT/summary"
envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD CANCELLED=false bash -e "$ROOT/publish.sh" >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && [ "$(grep -c ' failure$' "$ROOT/gh.log")" -eq 2 ] && ok "publish: sweep never ran → failure on EVERY stamped head, never a stale success" || bad "publish no-results: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log")"
# An empty completed sweep with nothing stamped is "no open PRs" for the
# schedule / comment case below. A closed event is not a separate exit.
rm -f "$WD/results.jsonl"; : > "$WD/results.jsonl"; : > "$WD/heads.txt"; printf '0' > "$WD/sweep.rc"; : > "$ROOT/gh.log"; : > "$ROOT/summary"
envrun env EVENT_PR_NUMBER= EVENT_HEAD_SHA= CANCELLED=false EVENT_ACTION= bash -e "$ROOT/publish.sh" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && [ ! -s "$ROOT/gh.log" ] && ok "publish: completed empty sweep with no heads exits 0 (schedule / comment with an empty queue)" || bad "publish empty-sweep schedule: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log")"
printf '1' > "$WD/sweep.rc"; : > "$ROOT/gh.log"; : > "$ROOT/summary"
envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD CANCELLED=false EVENT_ACTION=synchronize bash -e "$ROOT/publish.sh" >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && ok "publish: an empty result from a sweep that exited non-zero still fails closed" || bad "publish empty-sweep crashed: rc=$rc"
rm -f "$WD/sweep.rc" "$WD/results.jsonl"; : > "$ROOT/gh.log"; : > "$ROOT/summary"
envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD CANCELLED=false EVENT_ACTION=synchronize bash -e "$ROOT/publish.sh" >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && ok "publish: a sweep that never ran (no rc file) with no heads still fails closed" || bad "publish no-rc-file: rc=$rc"
printf '1 %s\n2 %s\n' "$HEAD" "$H2" > "$WD/heads.txt"   # restore the two stamped heads for the cases below
rm -f "$WD/results.jsonl"; : > "$WD/results.jsonl"; printf '0' > "$WD/sweep.rc"; : > "$ROOT/gh.log"; : > "$ROOT/summary"
envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD CANCELLED=false EVENT_ACTION=synchronize bash -e "$ROOT/publish.sh" >/dev/null 2>&1; rc=$?
rm -f "$WD/sweep.rc"
[ "$rc" -ne 0 ] && [ "$(grep -c ' failure$' "$ROOT/gh.log")" -eq 2 ] && ok "publish: an empty completed sweep WITH stamped heads still fails closed on every head (Codex review of #462)" || bad "publish closed-with-heads: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log")"
printf '{"number":null,"headSha":"","state":"failure","reason":"api-error","detail":"listing"}\n' > "$WD/results.jsonl"; : > "$ROOT/gh.log"; : > "$ROOT/summary"
envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD CANCELLED=false bash -e "$ROOT/publish.sh" >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && [ "$(grep -c ' failure$' "$ROOT/gh.log")" -eq 2 ] && ok "publish: sweep listing fault → failure on every stamped head" || bad "publish listing-fault: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log")"
: > "$WD/heads.txt"; rm -f "$WD/results.jsonl"; : > "$ROOT/gh.log"; : > "$ROOT/summary"
envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD CANCELLED=false bash -e "$ROOT/publish.sh" >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && grep -q 'NOT PUBLISHED' "$ROOT/summary" && ok "publish: nothing known at all → nonzero + loud summary line" || bad "publish nothing-known was silent (rc=$rc)"
# Codex round 5: event head always joins the stamped set; unstamped-but-unverdicted heads fail closed; job has no if:.
H3=dddddddddddddddddddddddddddddddddddddddd
: > "$ROOT/gh.log"; : > "$ROOT/summary"
GH_LIST="$(printf '1 %s\n' "$HEAD")" envrun env EVENT_PR_NUMBER=3 EVENT_HEAD_SHA=$H3 bash -e "$ROOT/pending.sh" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && grep -q "^3 $H3" "$WD/heads.txt" && grep -q "^$H3 pending" "$ROOT/gh.log" && ok "pending step: event head not in the listing is still stamped and recorded" || bad "event head not added: rc=$rc heads=$(tr '\n' ' ' < "$WD/heads.txt")"
printf '1 %s\n3 %s\n' "$HEAD" "$H3" > "$WD/heads.txt"; printf '{"number":1,"headSha":"%s","state":"success","reason":"pass","description":"pass: devin","fingerprint":"%s"}\n' "$HEAD" "$FP" > "$WD/results.jsonl"; : > "$ROOT/gh.log"; : > "$ROOT/summary"
GH_FP="$FP" envrun env EVENT_PR_NUMBER=3 EVENT_HEAD_SHA=$H3 CANCELLED=false bash -e "$ROOT/publish.sh" >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && grep -q "^$H3 failure" "$ROOT/gh.log" && grep -q "^$HEAD success" "$ROOT/gh.log" && ok "publish: a stamped head with no sweep verdict is published failure (never left pending/stale)" || bad "unverdicted head: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log")"
awk '/^jobs:/{f=1} f && /^    if:/{print}' "$WF" | grep . >/dev/null && bad "job-level if: present (a skipped run still replaces the queued one)" || ok "no job-level if: — every event runs the sweep"
# Codex round 6: trigger trust boundary, pending before any checkout, publish freshness re-check.
awk '/^on:/{f=1} /^permissions:/{f=0} f' "$WF" | grep -E '^\s*pull_request_review' >/dev/null && bad "pull_request_review trigger present (runs the workflow file from the PR merge commit)" || ok "no pull_request-class trigger: workflow file always read from the default branch"
awk '/^on:/{f=1} /^permissions:/{f=0} f' "$WF" | grep 'schedule:' >/dev/null && ok "schedule sweep present (reviews are picked up without a review-event trigger)" || bad "no schedule trigger"
first_step=$(awk '/^    steps:/{f=1;next} f && /^      - /{print; exit}' "$WF"); printf '%s' "$first_step" | grep 'Stamp pending' >/dev/null && ok "pending stamp is the FIRST step (before checkout/setup-node)" || bad "first step is not the pending stamp: $first_step"
# publish freshness: gh stub answers pulls/N with $GH_FP
cat > "$ROOT/bin/gh" <<'GHSTUB'
#!/bin/sh
case "$*" in
  *"--method POST"*) sha=""; st=""; for a in "$@"; do case "$a" in repos/*/statuses/*) sha=${a##*/};; state=*) st=${a#state=};; esac; done; echo "$sha $st" >> "$GH_LOG" ;;
  *"pulls?state=open"*) printf '%s\n' "$GH_LIST" ;;
  *"/pulls/"*)
    case "$*" in
      *merged_at*)
        # Live PR state for publish()'s closed/merged skip (#482). Map entries
        # are "N=state|merged_at", space-separated. Unknown numbers are open.
        [ "${GH_PR_STATE_FAIL:-}" = "1" ] && exit 22
        pr=""
        for a in "$@"; do
          case "$a" in
            repos/*/pulls/*) pr=${a##*/} ;;
          esac
        done
        found=""
        for ent in ${GH_PR_STATES:-1=open| 2=open|}; do
          case "$ent" in
            "$pr"=*) found=${ent#*=} ;;
          esac
        done
        if [ -n "$found" ]; then printf '%s' "$found"; else printf '%s' 'open|'; fi
        ;;
      *) printf '%s' "${GH_FP:-unavailable}" ;;
    esac
    ;;
  *) echo "stub: unexpected gh $*" >&2; exit 9 ;;
esac
GHSTUB
chmod +x "$ROOT/bin/gh"
FP='2026-09-04T12:00:00Z|h|b|3|0|2'
printf '1 %s\n' "$HEAD" > "$WD/heads.txt"; printf '{"number":1,"headSha":"%s","state":"success","reason":"pass","description":"pass: devin","fingerprint":"%s"}\n' "$HEAD" "$FP" > "$WD/results.jsonl"
: > "$ROOT/gh.log"; GH_FP="$FP" envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD CANCELLED=false bash -e "$ROOT/publish.sh" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && grep -q "^$HEAD success" "$ROOT/gh.log" && ok "publish: fingerprint unchanged → success written" || bad "publish fresh: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log")"
: > "$ROOT/gh.log"; GH_FP='2026-09-04T12:05:00Z|h|b|4|0|2' envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD CANCELLED=false bash -e "$ROOT/publish.sh" >/dev/null 2>&1; rc=$?
grep -q "^$HEAD pending" "$ROOT/gh.log" && ! grep -q "^$HEAD success" "$ROOT/gh.log" && ok "publish: state moved since evaluation → pending, never the stale success" || bad "publish stale: log=$(tr '\n' ' ' < "$ROOT/gh.log")"
: > "$ROOT/gh.log"; GH_FP='unavailable' envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD CANCELLED=false bash -e "$ROOT/publish.sh" >/dev/null 2>&1
grep -q "^$HEAD pending" "$ROOT/gh.log" && ok "publish: fingerprint re-read fails → pending (fail closed)" || bad "publish fp-unavailable: log=$(tr '\n' ' ' < "$ROOT/gh.log")"
printf '{"number":1,"headSha":"%s","state":"success","reason":"pass","description":"pass","fingerprint":""}\n' "$HEAD" > "$WD/results.jsonl"; : > "$ROOT/gh.log"; GH_FP="$FP" envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD CANCELLED=false bash -e "$ROOT/publish.sh" >/dev/null 2>&1
grep -q "^$HEAD pending" "$ROOT/gh.log" && ok "publish: success line without a fingerprint → pending" || bad "publish no-fp: log=$(tr '\n' ' ' < "$ROOT/gh.log")"
# Codex round 7: status-churn cap. No workflow_dispatch; hourly schedule; scheduled runs stamp no pending
# and write only on change; every status POST is checked and a failure makes the job red.
awk '/^on:/{f=1} /^permissions:/{f=0} f' "$WF" | grep 'workflow_dispatch' >/dev/null && bad "workflow_dispatch present (runs any branch's copy of this file with the status token)" || ok "no workflow_dispatch trigger"
awk '/^on:/{f=1} /^permissions:/{f=0} f' "$WF" | grep -E 'cron: "[0-9]+ \* \* \* \*"' >/dev/null && ok "schedule is hourly, not every few minutes (1,000-status cap per SHA)" || bad "schedule cron is not hourly: $(grep -n cron "$WF")"
# gh stub v3: also answers commits/SHA/status with $GH_CUR ("state|desc") and fails POSTs when GH_POST_FAIL=1
cat > "$ROOT/bin/gh" <<'GHSTUB'
#!/bin/sh
case "$*" in
  *"--method POST"*) [ "${GH_POST_FAIL:-}" = "1" ] && { echo "HTTP 422: too many statuses" >&2; exit 22; }; sha=""; st=""; desc=""; for a in "$@"; do case "$a" in repos/*/statuses/*) sha=${a##*/};; state=*) st=${a#state=};; description=*) desc=${a#description=};; esac; done; echo "$sha $st" >> "$GH_LOG"; if [ -n "${GH_DESC_LOG:-}" ]; then printf '%s\n' "$desc" >> "$GH_DESC_LOG"; fi ;;
  *"pulls?state=open"*) [ "${GH_LIST_FAIL:-}" = "1" ] && exit 22; printf '%s\n' "$GH_LIST" ;;
  *"/commits/"*"/status"*) [ "${GH_GET_FAIL:-}" = "1" ] && { echo "HTTP 502: bad gateway" >&2; exit 22; }; printf '%s\n' "${GH_CUR:-}" ;;
  *"/pulls/"*)
    case "$*" in
      *merged_at*)
        # Live PR state for publish()'s closed/merged skip (#482). Map entries
        # are "N=state|merged_at", space-separated. Unknown numbers are open.
        [ "${GH_PR_STATE_FAIL:-}" = "1" ] && exit 22
        pr=""
        for a in "$@"; do
          case "$a" in
            repos/*/pulls/*) pr=${a##*/} ;;
          esac
        done
        found=""
        for ent in ${GH_PR_STATES:-1=open| 2=open|}; do
          case "$ent" in
            "$pr"=*) found=${ent#*=} ;;
          esac
        done
        if [ -n "$found" ]; then printf '%s' "$found"; else printf '%s' 'open|'; fi
        ;;
      *) printf '%s' "${GH_FP:-unavailable}" ;;
    esac
    ;;
  *) echo "stub: unexpected gh $*" >&2; exit 9 ;;
esac
GHSTUB
chmod +x "$ROOT/bin/gh"
: > "$ROOT/gh.log"; : > "$ROOT/summary"
GH_LIST="$(printf '1 %s\n2 %s\n' "$HEAD" "$H2")" envrun env IS_SCHEDULE=true EVENT_PR_NUMBER='' EVENT_HEAD_SHA='' bash -e "$ROOT/pending.sh" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && [ ! -s "$ROOT/gh.log" ] && [ "$(wc -l < "$WD/heads.txt" | tr -d ' ')" -eq 2 ] && ok "schedule: pending step lists heads but stamps NOTHING" || bad "schedule pending: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log")"
printf '1 %s\n' "$HEAD" > "$WD/heads.txt"; printf '{"number":1,"headSha":"%s","state":"success","reason":"pass","description":"pass: devin","fingerprint":"%s"}\n' "$HEAD" "$FP" > "$WD/results.jsonl"
: > "$ROOT/gh.log"; GH_FP="$FP" GH_CUR="success|pass: devin" envrun env IS_SCHEDULE=true EVENT_PR_NUMBER='' CANCELLED=false bash -e "$ROOT/publish.sh" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && [ ! -s "$ROOT/gh.log" ] && ok "schedule: unchanged verdict → NO status write (churn cap)" || bad "schedule unchanged wrote: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log")"
: > "$ROOT/gh.log"; GH_FP="$FP" GH_CUR="pending|UNREVIEWED: no receipt at head" envrun env IS_SCHEDULE=true EVENT_PR_NUMBER='' CANCELLED=false bash -e "$ROOT/publish.sh" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && grep -q "^$HEAD success" "$ROOT/gh.log" && ok "schedule: changed verdict → written" || bad "schedule changed not written: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log")"
: > "$ROOT/gh.log"; GH_FP="$FP" GH_CUR="success|pass: devin" envrun env IS_SCHEDULE=false EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD CANCELLED=false bash -e "$ROOT/publish.sh" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && grep -q "^$HEAD success" "$ROOT/gh.log" && ok "event run: always writes (pending was stamped first)" || bad "event run skipped a write: rc=$rc"
: > "$ROOT/gh.log"; : > "$ROOT/summary"; GH_FP="$FP" GH_POST_FAIL=1 envrun env IS_SCHEDULE=false EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD CANCELLED=false bash -e "$ROOT/publish.sh" >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && grep -q 'status write FAILED' "$ROOT/summary" && ok "publish: a failed status POST is an error and the job is red (never 'published')" || bad "failed POST ignored: rc=$rc summary=$(tr '\n' ' ' < "$ROOT/summary")"
: > "$ROOT/gh.log"; : > "$ROOT/summary"; GH_LIST="$(printf '1 %s\n' "$HEAD")" GH_POST_FAIL=1 envrun env IS_SCHEDULE=false EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD bash -e "$ROOT/pending.sh" >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && grep -q 'pending stamp FAILED' "$ROOT/summary" && ok "pending step: a failed stamp is an error, not a silent skip" || bad "failed pending stamp ignored: rc=$rc"
# Codex round 8: event runs write non-event heads only on change; a failed pending step makes the job red.
printf '1 %s\n2 %s\n' "$HEAD" "$H2" > "$WD/heads.txt"
printf '{"number":1,"headSha":"%s","state":"success","reason":"pass","description":"pass: devin","fingerprint":"%s"}\n{"number":2,"headSha":"%s","state":"success","reason":"pass","description":"pass: devin","fingerprint":"%s"}\n' "$HEAD" "$FP" "$H2" "$FP" > "$WD/results.jsonl"
: > "$ROOT/gh.log"; GH_FP="$FP" GH_CUR="success|pass: devin" envrun env IS_SCHEDULE=false EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD CANCELLED=false bash -e "$ROOT/publish.sh" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && grep -q "^$HEAD success" "$ROOT/gh.log" && ! grep -q "^$H2 " "$ROOT/gh.log" && ok "event run: the event head is written; an unchanged NON-event head is not (no amplification)" || bad "event-run amplification: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log")"
: > "$ROOT/gh.log"; : > "$ROOT/summary"; GH_FP="$FP" GH_CUR="" envrun env IS_SCHEDULE=false EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD HEADS_OUTCOME=failure CANCELLED=false bash -e "$ROOT/publish.sh" >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && grep -q 'pending stamp step FAILED' "$ROOT/summary" && ok "publish: a failed pending step (continue-on-error) still makes the job red" || bad "HEADS_OUTCOME failure ignored: rc=$rc"
printf 'garbage not json\n' > "$WD/results.jsonl"; printf '1 %s\n' "$HEAD" > "$WD/heads.txt"; : > "$ROOT/gh.log"
envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD CANCELLED=false bash -e "$ROOT/publish.sh" >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && [ "$(grep -c ' failure$' "$ROOT/gh.log")" -ge 1 ] && ok "publish: unparseable sweep output → failure, never success" || bad "publish garbage: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log")"

# #324: cross-step files must survive the workspace clean that actions/checkout performs between
# the pending step and the publish step. Simulate: pending step writes into RUNNER_TEMP, the
# workspace directory is wiped, the publish step still finds the heads file.
WS="$ROOT/ws"; rm -rf "$WS"; mkdir -p "$WS"; : > "$ROOT/gh.log"; : > "$ROOT/summary"
( cd "$WS" && GH_LIST="$(printf '1 %s\n' "$HEAD")" RUNNER_TEMP="$WD" GH_LOG="$ROOT/gh.log" GITHUB_STEP_SUMMARY="$ROOT/summary" GH_REPO=x/y STATUS_CONTEXT=review-evidence TARGET_URL=http://t PATH="$ROOT/bin:$PATH" EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD IS_SCHEDULE=false bash -e "$ROOT/pending.sh" >/dev/null 2>&1 )
rm -rf "$WS"; mkdir -p "$WS"   # the checkout wipes the workspace
printf '{"number":1,"headSha":"%s","state":"success","reason":"pass","description":"pass: devin","fingerprint":"%s"}\n' "$HEAD" "$FP" > "$WD/results.jsonl"
: > "$ROOT/gh.log"; ( cd "$WS" && RUNNER_TEMP="$WD" GH_LOG="$ROOT/gh.log" GITHUB_STEP_SUMMARY="$ROOT/summary" GH_REPO=x/y STATUS_CONTEXT=review-evidence TARGET_URL=http://t GH_FP="$FP" PATH="$ROOT/bin:$PATH" EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD IS_SCHEDULE=false CANCELLED=false bash -e "$ROOT/publish.sh" >/dev/null 2>&1 ); rc=$?
[ "$rc" -eq 0 ] && grep -q "^$HEAD success" "$ROOT/gh.log" && [ -s "$WD/heads.txt" ] && ok "#324: heads file written before the workspace wipe is read by the publish step (RUNNER_TEMP)" || bad "#324: publish after workspace wipe rc=$rc heads=$(cat "$WD/heads.txt" 2>/dev/null)"
grep -qE '(^|[^$/])heads\.txt' "$WF" && bad "#324: a bare heads.txt reference remains in the workflow" || ok "#324: every cross-step file is addressed under RUNNER_TEMP"

# #329: a crashed publish step must overwrite the event head's pending with
# `error`. `if: failure()` must NOT run on a normal "sweep found failures,
# publish succeeded" path — that path already wrote a real `failure` verdict.
rec=$(grep -n 'name: Stamp error on the event head if publish crashed' "$WF" | cut -d: -f1)
[ -n "$rec" ] && [ -n "$pub" ] && [ "$pub" -lt "$rec" ] && ok "#329: crash-error step is after publish" || bad "#329: crash-error step missing or before publish (pub=$pub rec=$rec)"
if [ -n "$rec" ] && [ -n "$pub" ]; then
  sed -n "$((pub+1)),$((rec-1))p" "$WF" | grep -E '^      - (name:|uses:)' >/dev/null \
    && bad "#329: a step sits between publish and the crash-error recovery" \
    || ok "#329: crash-error step is immediately after publish"
fi
# The YAML `if:` key — not a substring in the step's comment block. Codex
# round 2: grepping a line range that includes `# ... if: failure() ...`
# stayed green after the real key was deleted (Actions then defaults to
# success(), so recovery never runs after a Publish crash).
crash_error_if_is_failure() {
  local file="$1" rec_line
  rec_line=$(grep -n 'name: Stamp error on the event head if publish crashed' "$file" | head -1 | cut -d: -f1)
  [ -n "$rec_line" ] || return 1
  awk -v s="$rec_line" '
    NR < s { next }
    NR > s && /^      - / { exit }
    /^[[:space:]]*#/ { next }
    /^[[:space:]]*run:/ { exit }
    /^[[:space:]]*if:[[:space:]]*failure\(\)[[:space:]]*$/ { found=1 }
    END { exit found ? 0 : 1 }
  ' "$file"
}
mutate_crash_error_if() {
  local out="$1" mode="$2"
  awk -v rec="$rec" -v mode="$mode" '
    NR < rec { print; next }
    NR > rec && /^      - / { rest=1 }
    rest { print; next }
    /^[[:space:]]*#/ { print; next }
    /^[[:space:]]*run:/ { rest=1; print; next }
    /^[[:space:]]*if:[[:space:]]*failure\(\)[[:space:]]*$/ {
      if (mode == "delete") next
      if (mode == "always") sub(/failure\(\)/, "always()")
    }
    { print }
  ' "$WF" > "$out"
}
if crash_error_if_is_failure "$WF"; then
  ok "#329: crash-error step YAML if: key is failure() (comments ignored)"
else
  bad "#329: crash-error step trigger is not a YAML if: failure() key"
fi
# Non-vacuousness: comments still mention `if: failure()`; the real key is
# wrong. The helper must FAIL — this is the Codex round-2 planted defect.
mutate_crash_error_if "$ROOT/wf-always.yml" always
if crash_error_if_is_failure "$ROOT/wf-always.yml"; then
  bad "#329 mutation: if: always() (comments still say failure()) still passed"
else
  ok "#329 mutation: if: always() with comments mentioning failure() is rejected"
fi
mutate_crash_error_if "$ROOT/wf-deleted.yml" delete
if crash_error_if_is_failure "$ROOT/wf-deleted.yml"; then
  bad "#329 mutation: deleted if: key (comments still say failure()) still passed"
else
  ok "#329 mutation: deleted YAML if: key with comments mentioning failure() is rejected"
fi
extract "$rec" > "$ROOT/recover.sh"
grep -q 'state="error"' "$ROOT/recover.sh" && grep -q 'review-evidence sensor crashed' "$ROOT/recover.sh" \
  && grep -q 'target_url="$TARGET_URL"' "$ROOT/recover.sh" \
  && grep -q 'EVENT_HEAD_SHA' "$ROOT/recover.sh" && grep -qF '[0-9a-f]{40}' "$ROOT/recover.sh" \
  && grep -q 'status read FAILED' "$ROOT/recover.sh" && ! grep -qF '|| true' "$ROOT/recover.sh" \
  && ok "#329: recovery POSTs state=error, names the crash, reuses TARGET_URL, guards 40-hex SHA, GET failure is not swallowed" \
  || bad "#329: recovery script missing error POST / SHA guard / TARGET_URL / GET fail-closed (see $ROOT/recover.sh)"

# Crash: heads.txt gone (the live #324 class of incident). Publish exits
# nonzero without overwriting pending; recovery then stamps error.
rm -f "$WD/heads.txt" "$WD/results.jsonl"
: > "$ROOT/gh.log"; : > "$ROOT/summary"
printf '%s pending\n' "$HEAD" > "$ROOT/gh.log"
GH_CUR="pending|IN PROGRESS: re-evaluating review evidence for PR 1" \
  envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD CANCELLED=false bash -e "$ROOT/publish.sh" >/dev/null 2>&1; pub_rc=$?
[ "$pub_rc" -ne 0 ] && ! grep -qE "^(${HEAD}|${H2}) (failure|success|error)$" "$ROOT/gh.log" \
  && ok "#329: publish crash (missing heads.txt) exits nonzero and does not overwrite pending" \
  || bad "#329: publish crash did not leave pending (rc=$pub_rc log=$(tr '\n' ' ' < "$ROOT/gh.log"))"
GH_CUR="pending|IN PROGRESS: re-evaluating review evidence for PR 1" \
  envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD bash -e "$ROOT/recover.sh" >/dev/null 2>&1; rec_rc=$?
[ "$rec_rc" -eq 0 ] && grep -q "^$HEAD error" "$ROOT/gh.log" && ! grep -q "^$HEAD failure" "$ROOT/gh.log" \
  && ok "#329: after publish crash, recovery flips the event head pending → error (not failure, not left pending)" \
  || bad "#329: recovery after crash: rc=$rec_rc log=$(tr '\n' ' ' < "$ROOT/gh.log")"

# Regression: sweep produced a real failure verdict and publish succeeded.
# if: failure() must not run — we do not invoke recover.sh. Status stays
# `failure`, never `error`.
printf '1 %s\n2 %s\n' "$HEAD" "$H2" > "$WD/heads.txt"
printf '{"number":1,"headSha":"%s","state":"success","reason":"pass","description":"pass: devin","fingerprint":"%s"}\n{"number":2,"headSha":"%s","state":"failure","reason":"same-vendor-reviewer","description":"same-vendor-reviewer: grok"}\n' "$HEAD" "$FP" "$H2" > "$WD/results.jsonl"
: > "$ROOT/gh.log"; : > "$ROOT/summary"
GH_FP="$FP" GH_CUR="" envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD CANCELLED=false bash -e "$ROOT/publish.sh" >/dev/null 2>&1; pub_rc=$?
[ "$pub_rc" -eq 0 ] && grep -q "^$HEAD success" "$ROOT/gh.log" && grep -q "^$H2 failure" "$ROOT/gh.log" && ! grep -q ' error$' "$ROOT/gh.log" \
  && ok "#329: normal failure verdict: publish succeeds (rc=0), so if: failure() does not fire; no error stamp" \
  || bad "#329: normal failure path: rc=$pub_rc log=$(tr '\n' ' ' < "$ROOT/gh.log")"

# Publish no longer exits 1 for an event-PR failure verdict, but if GitHub ever
# ran recovery after a real failure was written, do not clobber it with error.
printf '1 %s\n' "$HEAD" > "$WD/heads.txt"
printf '{"number":1,"headSha":"%s","state":"failure","reason":"same-vendor-reviewer","description":"same-vendor-reviewer: grok"}\n' "$HEAD" > "$WD/results.jsonl"
: > "$ROOT/gh.log"; : > "$ROOT/summary"
GH_FP="$FP" GH_CUR="" envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD CANCELLED=false bash -e "$ROOT/publish.sh" >/dev/null 2>&1; pub_rc=$?
[ "$pub_rc" -eq 0 ] && grep -q "^$HEAD failure" "$ROOT/gh.log" || bad "#329: event-PR failure publish did not write failure or exited nonzero (rc=$pub_rc log=$(tr '\n' ' ' < "$ROOT/gh.log"))"
GH_CUR="failure|same-vendor-reviewer: grok" \
  envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD bash -e "$ROOT/recover.sh" >/dev/null 2>&1; rec_rc=$?
[ "$rec_rc" -eq 0 ] && grep -q "^$HEAD failure" "$ROOT/gh.log" && ! grep -q "^$HEAD error" "$ROOT/gh.log" \
  && ok "#329: recovery no-ops when publish already wrote a terminal failure (does not clobber with error)" \
  || bad "#329: recovery clobbered a published failure: rc=$rec_rc log=$(tr '\n' ' ' < "$ROOT/gh.log")"

# Same guard, success branch (a POST can succeed and the step still exit 1).
: > "$ROOT/gh.log"; : > "$ROOT/summary"
GH_CUR="success|pass: devin" \
  envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD bash -e "$ROOT/recover.sh" >/dev/null 2>&1; rec_rc=$?
[ "$rec_rc" -eq 0 ] && [ ! -s "$ROOT/gh.log" ] \
  && ok "#329: recovery no-ops when publish already wrote success (does not clobber with error)" \
  || bad "#329: recovery clobbered a published success: rc=$rec_rc log=$(tr '\n' ' ' < "$ROOT/gh.log")"

# Same guard, error branch (do not POST another error over an existing one).
: > "$ROOT/gh.log"; : > "$ROOT/summary"
GH_CUR="error|error: review-evidence sensor crashed evaluating this head — see the run for detail" \
  envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD bash -e "$ROOT/recover.sh" >/dev/null 2>&1; rec_rc=$?
[ "$rec_rc" -eq 0 ] && [ ! -s "$ROOT/gh.log" ] \
  && ok "#329: recovery no-ops when the head already has error" \
  || bad "#329: recovery re-posted error over existing error: rc=$rec_rc log=$(tr '\n' ' ' < "$ROOT/gh.log")"

# A failed status GET must not be treated as "no terminal status". Concrete
# Codex round-2 sequence: publish wrote a real verdict, GET transiently
# fails, recovery must exit nonzero WITHOUT POSTing error.
: > "$ROOT/gh.log"; : > "$ROOT/summary"
GH_GET_FAIL=1 GH_CUR="failure|same-vendor-reviewer: grok" \
  envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD bash -e "$ROOT/recover.sh" >/dev/null 2>&1; rec_rc=$?
[ "$rec_rc" -ne 0 ] && [ ! -s "$ROOT/gh.log" ] && grep -q 'status read FAILED' "$ROOT/summary" \
  && ok "#329: failed status GET exits nonzero and does not POST error (does not clobber)" \
  || bad "#329: failed GET posted or looked green: rc=$rec_rc log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary")"

# Scheduled/comment event: no 40-hex event head → recovery writes nothing.
: > "$ROOT/gh.log"; : > "$ROOT/summary"
envrun env EVENT_PR_NUMBER='' EVENT_HEAD_SHA='' bash -e "$ROOT/recover.sh" >/dev/null 2>&1; rec_rc=$?
[ "$rec_rc" -eq 0 ] && [ ! -s "$ROOT/gh.log" ] \
  && ok "#329: recovery with no event head is a no-op (scheduled/comment run)" \
  || bad "#329: recovery without SHA: rc=$rec_rc log=$(tr '\n' ' ' < "$ROOT/gh.log")"

# Recovery's own status write failing must not look like success.
: > "$ROOT/gh.log"; : > "$ROOT/summary"
GH_POST_FAIL=1 GH_CUR="pending|IN PROGRESS: re-evaluating" \
  envrun env EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD bash -e "$ROOT/recover.sh" >/dev/null 2>&1; rec_rc=$?
[ "$rec_rc" -ne 0 ] && grep -q 'error stamp FAILED' "$ROOT/summary" \
  && ok "#329: recovery POST failure exits nonzero (never looks like success)" \
  || bad "#329: recovery POST failure was silent/green: rc=$rec_rc summary=$(tr '\n' ' ' < "$ROOT/summary")"

if command -v actionlint >/dev/null 2>&1; then
  out=$(actionlint "$WF" 2>&1); [ $? -eq 0 ] && ok "actionlint clean" || bad "actionlint: $out"
else
  echo "  skip — actionlint not installed (ci-conventions covers it in CI)"
fi

extreview() { printf '<!-- owner-attested-review:v1\\nhead-sha: %s\\nreviewer-vendor: %s\\nresult: %s\\n-->' "$1" "$2" "$3"; }

echo "# #366 — owner-attested review for a vendor with no GitHub App (Claude), or one the config exempts (Codex, ownerCountersignVendors, D-019)"
d=$(fx_new x1); fx_files "$d" src/app.ts; fx_commits "$d" "$GROK"; fx_comments "$d" "$OWNER|MEMBER|-|0|9|2026-09-04T12:00:00Z|$(extreview "$HEAD" claude pass)"
expect "(x1) grok author + owner-attested claude PASS" "$d" pass success 0
d=$(fx_new x2); fx_commits "$d" "$GROK"; fx_comments "$d" "$OWNER|MEMBER|-|0|9|2026-09-04T12:00:00Z|$(extreview "$HEAD" claude fail)"
expect "(x2) grok author + owner-attested claude FAIL" "$d" changes-requested failure 1
d=$(fx_new x3); fx_commits "$d" "$GROK"; fx_comments "$d" "$OWNER|MEMBER|-|0|9|2026-09-04T12:00:00Z|$(extreview "$HEAD" grok pass)"
expect "(x3) attested vendor already has a real App identity (grok) → refused, not evidence, with ownerCountersignVendors present (D-019 exempts codex only)" "$d" no-receipt-at-head pending 0
d=$(fx_new x3c); fx_files "$d" src/app.ts; fx_commits "$d" "$GROK"; fx_comments "$d" "$OWNER|MEMBER|-|0|9|2026-09-04T12:00:00Z|$(extreview "$HEAD" codex pass)"
expect "(x3c) owner-attested codex PASS stays accepted beside the Codex App identity: ownerCountersignVendors names codex (Mark, 2026-10-23, D-019)" "$d" pass success 0
d=$(fx_new x3d); fx_commits "$d" "$GROK"; fx_comments "$d" "$OWNER|MEMBER|-|0|9|2026-09-04T12:00:00Z|$(extreview "$HEAD" codex fail)"
expect "(x3d) owner-attested codex FAIL still blocks (the exemption opens both directions)" "$d" changes-requested failure 1
node -e 'const c=require(process.argv[1]); delete c.ownerCountersignVendors; process.stdout.write(JSON.stringify(c))' "$CFG" > "$ROOT/no-ocv.json"
d=$(fx_new x3e); fx_commits "$d" "$GROK"; fx_comments "$d" "$OWNER|MEMBER|-|0|9|2026-09-04T12:00:00Z|$(extreview "$HEAD" codex pass)"
expect "(x3e) without ownerCountersignVendors the Codex App identity closes the countersign (#366 rule, nothing implicit)" "$d" no-receipt-at-head pending 0 "$ROOT/no-ocv.json"
node -e 'const c=require(process.argv[1]); c.ownerCountersignVendors=["codex","grok"]; process.stdout.write(JSON.stringify(c))' "$CFG" > "$ROOT/ocv-grok.json"
d=$(fx_new x3f); fx_files "$d" src/app.ts; fx_commits "$d" "$DEVIN"; fx_comments "$d" "$OWNER|MEMBER|-|0|9|2026-09-04T12:00:00Z|$(extreview "$HEAD" grok pass)"
expect "(x3f) the exemption is config-driven: a config that lists grok opens grok's countersign (the shipped config does not, see x3)" "$d" pass success 0 "$ROOT/ocv-grok.json"
for spec in 'c.ownerCountersignVendors=["claude"]' 'c.ownerCountersignVendors=["coderabbit"]' 'c.ownerCountersignVendors=["independent"]' 'c.ownerCountersignVendors=["codex","codex"]' 'c.ownerCountersignVendors="codex"' 'c.ownerCountersignVendors=null' 'c.ownerCountersignVendors=["bogus"]'; do
  node -e 'const c=require(process.argv[1]); eval(process.argv[2]); process.stdout.write(JSON.stringify(c))' "$CFG" "$spec" > "$ROOT/ocv-bad.json"
  expect "(x3g) config rejects: $spec" "$d" config-error failure 1 "$ROOT/ocv-bad.json"
done
d=$(fx_new x4); fx_commits "$d" "$OWNER"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" claude)" "$OWNER|MEMBER|-|0|9|2026-09-04T12:00:00Z|$(extreview "$HEAD" claude pass)"
expect "(x4) owner attests author-vendor claude, then attests reviewer-vendor claude → same-vendor" "$d" same-vendor-reviewer failure 1
d=$(fx_new x5); fx_commits "$d" "$GROK"; fx_comments "$d" "$DEVIN|MEMBER|-|0|9|2026-09-04T12:00:00Z|$(extreview "$HEAD" claude pass)"
expect "(x5) non-owner login posting the marker is not evidence" "$d" no-receipt-at-head pending 0
d=$(fx_new x6); fx_commits "$d" "$GROK"; fx_comments "$d" "$OWNER|MEMBER|-|0|9|2026-09-04T12:00:00Z|$(extreview "$PREV" claude pass)"
expect "(x6) owner-attested review at a stale head" "$d" stale-head-only pending 0
d=$(fx_new x7); fx_files "$d" src/app.ts; fx_commits "$d" "$GROK"; fx_comments "$d" "$OWNER|MEMBER|-|0|9|2026-09-04T10:00:00Z|$(extreview "$HEAD" claude fail)" "$OWNER|MEMBER|-|0|10|2026-09-04T12:00:00Z|$(extreview "$HEAD" claude pass)"
expect "(x7) newest-wins: older claude FAIL, newer claude PASS" "$d" pass success 0
d=$(fx_new x8); fx_commits "$d" "$GROK"; fx_comments "$d" "$OWNER|MEMBER|-|0|9|2026-09-04T10:00:00Z|$(extreview "$HEAD" claude pass)" "$OWNER|MEMBER|-|0|10|2026-09-04T12:00:00Z|lgtm|$DEVIN"
expect "(x8) resurrection attack: a later comment WIPED ENTIRELY by a non-owner (unparseable body) must NOT resurrect the earlier PASS — review round 1, finding 1" "$d" no-receipt-at-head pending 0
d=$(fx_new x8b); fx_commits "$d" "$GROK"; fx_comments "$d" "$OWNER|MEMBER|-|0|9|2026-09-04T10:00:00Z|$(extreview "$HEAD" claude pass)" "$OWNER|MEMBER|-|0|10|2026-09-04T12:00:00Z|$(extreview "$HEAD" human fail)|$DEVIN"
expect "(x8b) tombstone binds to a fixed key, not the tampered comment's rewritten vendor field" "$d" no-receipt-at-head pending 0
d=$(fx_new x9); fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|9|2026-09-04T12:00:00Z|$(extreview "$HEAD" claude fail)"
expect "(x9) real devin APPROVE + owner-attested claude FAIL → fail dominates" "$d" changes-requested failure 1
d=$(fx_new x10); fx_commits "$d" "$GROK"; fx_comments "$d" "$OWNER|MEMBER|-|0|9|2026-09-04T12:00:00Z|$(extreview "$HEAD" bogus-vendor pass)"
expect "(x10) reviewer-vendor not in attestationVendors is not evidence" "$d" no-receipt-at-head pending 0
d=$(fx_new x11); fx_commits "$d" "$GROK"; fx_comments "$d" "$OWNER|MEMBER|-|0|9|2026-09-04T12:00:00Z|$(extreview "$HEAD" owner pass)"
expect "(x11) reviewer-vendor 'owner' is never a reviewer identity" "$d" no-receipt-at-head pending 0
d=$(fx_new x12); fx_commits "$d" "$GROK"; fx_comments "$d" "$OWNER|NONE|-|0|9|2026-09-04T12:00:00Z|$(extreview "$HEAD" claude pass)"
expect "(x12) owner login without OWNER/MEMBER association is not evidence" "$d" no-receipt-at-head pending 0
d=$(fx_new x13); fx_files "$d" src/app.ts; fx_commits "$d" "$GROK"; fx_comments "$d" "$OWNER|MEMBER|-|0|9|2026-09-04T12:00:00Z|$(extreview "$HEAD" claude pass)"
expect "(x13) claude (no App identity) is a valid external vendor, distinct from grok author" "$d" pass success 0
d=$(fx_new x14); fx_commits "$d" "$GROK"; fx_comments "$d" "$OWNER|MEMBER|-|0|9|2026-09-04T12:00:00Z|$(extreview "$HEAD" devin pass)"
expect "(x14) fake devin claim on a grok PR (different vendor than author) is refused — isolates the App-vendor block, not same-vendor-reviewer" "$d" no-receipt-at-head pending 0
d=$(fx_new x15); fx_commits "$d" "$GROK"; fx_comments "$d" "$OWNER|MEMBER|-|0|9|2026-09-04T12:00:00Z|$(extreview "$HEAD" coderabbit pass)"
expect "(x15) fake coderabbit claim is refused too — coderabbit can't even reach the block list, config rejects it from attestationVendors outright" "$d" no-receipt-at-head pending 0

echo "# #385 — trusted Mini Codex attribution (authorCommits allowlist)"
d=$(fx_new 385both); fx_files "$d" src/app.ts; fx_commits "$d" "$MINI|$MINI|true|$MINI_SHA1" "$MINI|$MINI|true|$MINI_SHA2"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(385-both) both approved Mini SHAs resolve to Codex" "$d" pass success 0
expect_av "(385-both)" '["codex"]'
d=$(fx_new 385sha2); fx_files "$d" src/app.ts; fx_commits "$d" "$MINI|$MINI|true|$MINI_SHA2"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(385-sha2) second approved Mini SHA is Codex-attributed" "$d" pass success 0
expect_av "(385-sha2)" '["codex"]'

# Denied SHAs stay unresolved even with verified=true AND owner attestation.
wrong=${MINI_SHA1%?}6
d=$(fx_new 385chg); fx_commits "$d" "$MINI|$MINI|true|$wrong"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" codex)"
expect "(385-changed) one-character-changed Mini SHA is unresolved" "$d" identity-unresolved failure 1
expect_detail "(385-changed)" "commit-not-allowed"
d=$(fx_new 385other); fx_commits "$d" "$MINI|$MINI|true|$HEAD"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" codex)"
expect "(385-other) another full Mini SHA is unresolved" "$d" identity-unresolved failure 1
expect_detail "(385-other)" "commit-not-allowed"
d=$(fx_new 385short); fx_commits "$d" "$MINI|$MINI|true|5ced138"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" codex)"
expect "(385-short) short Mini SHA is unresolved" "$d" identity-unresolved failure 1
expect_detail "(385-short)" "commit-not-allowed"
d=$(fx_new 385miss); fx_commits "$d" "$MINI|$MINI|true|$MINI_SHA1"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" codex)"
set_commit_sha "$d/commits.json" DELETE
expect "(385-missing) missing Mini SHA is unresolved" "$d" identity-unresolved failure 1
expect_detail "(385-missing)" "commit-not-allowed"
d=$(fx_new 385num); fx_commits "$d" "$MINI|$MINI|true|$MINI_SHA1"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" codex)"
set_commit_sha "$d/commits.json" NUM
expect "(385-num) numeric Mini SHA is structured denial, not a crash" "$d" identity-unresolved failure 1
expect_detail "(385-num)" "commit-not-allowed"
d=$(fx_new 385obj); fx_commits "$d" "$MINI|$MINI|true|$MINI_SHA1"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" codex)"
set_commit_sha "$d/commits.json" OBJ
expect "(385-obj) object Mini SHA with .slice is structured denial, not a crash" "$d" identity-unresolved failure 1
expect_detail "(385-obj)" "commit-not-allowed"
d=$(fx_new 385up); fx_commits "$d" "$MINI|$MINI|true|$(printf '%s' "$MINI_SHA1" | tr 'a-f' 'A-F')"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" codex)"
expect "(385-upper) uppercase Mini SHA is unresolved" "$d" identity-unresolved failure 1
expect_detail "(385-upper)" "commit-not-allowed"

# Unsigned allowed SHA: attestation + independent review still required.
d=$(fx_new 385u0); fx_commits "$d" "$MINI|$MINI|false|$MINI_SHA1"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(385-unattested) unsigned allowed Mini SHA resolves to codex without attestation (D-014; the authorCommits restriction still applies, see cg12)" "$d" pass success 0; expect_av "(385-unattested)" '["codex"]'
d=$(fx_new 385ustale); fx_commits "$d" "$MINI|$MINI|false|$MINI_SHA1"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$PREV" codex)"
expect "(385-stale-att) a stale attestation is ignored and the allowed Mini SHA still resolves (D-014)" "$d" pass success 0
d=$(fx_new 385uinv); fx_commits "$d" "$MINI|$MINI|false|$MINI_SHA1"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" bogus)"
expect "(385-invalid-att) an invalid attestation is ignored and the allowed Mini SHA still resolves (D-014)" "$d" pass success 0
d=$(fx_new 385upend); fx_commits "$d" "$MINI|$MINI|false|$MINI_SHA1"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" codex)"
expect "(385-att-noreview) unsigned allowed Mini SHA with valid attestation, no review" "$d" no-receipt-at-head pending 0
expect_av "(385-att-noreview)" '["codex"]'
d=$(fx_new 385uok); fx_commits "$d" "$MINI|$MINI|false|$MINI_SHA1"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" codex)"
expect "(385-att-review) unsigned allowed Mini SHA with attestation + independent App review" "$d" pass success 0
expect_av "(385-att-review)" '["codex"]'

# Reviewer eligibility: Codex cannot review its own allowed author; Claude or a listed App can.
# (#470: both Codex paths, the App identity and the owner countersign, obey the same-vendor rule.)
d=$(fx_new 385cx); fx_commits "$d" "$MINI|$MINI|true|$MINI_SHA1"; fx_comments "$d" "$CODEX|NONE|$CODEX_APP|$CODEX_APPID|9|2026-09-04T12:00:00Z|$(receipt "$HEAD" pass)"
expect "(385-codex-review) Codex App reviewer PASS is rejected for allowed Codex authors" "$d" same-vendor-reviewer failure 1
d=$(fx_new 385cx2); fx_commits "$d" "$MINI|$MINI|true|$MINI_SHA1"; fx_comments "$d" "$OWNER|MEMBER|-|0|9|2026-09-04T12:00:00Z|$(extreview "$HEAD" codex pass)"
expect "(385-codex-countersign) owner-attested codex PASS is rejected for allowed Codex authors too" "$d" same-vendor-reviewer failure 1
d=$(fx_new 385cl); fx_files "$d" src/app.ts; fx_commits "$d" "$MINI|$MINI|true|$MINI_SHA1"; fx_comments "$d" "$OWNER|MEMBER|-|0|9|2026-09-04T12:00:00Z|$(extreview "$HEAD" claude pass)"
expect "(385-claude-review) eligible Claude owner-attested review passes" "$d" pass success 0
d=$(fx_new 385cr); fx_files "$d" src/app.ts; fx_commits "$d" "$MINI|$MINI|true|$MINI_SHA1"; fx_reviews "$d" "$CR|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(385-cr-review) configured independent App review passes" "$d" pass success 0

# Attestation unions with Codex; both contributing vendors are ineligible reviewers.
d=$(fx_new 385un); fx_commits "$d" "$MINI|$MINI|false|$MINI_SHA1"; fx_reviews "$d" "$CR|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" grok)"
expect "(385-union) attesting grok unions with Codex, never replaces it" "$d" pass success 0
expect_av "(385-union)" '["codex","grok"]'
d=$(fx_new 385ung); fx_commits "$d" "$MINI|$MINI|false|$MINI_SHA1"; fx_reviews "$d" "$GROK|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-09-04T09:00:00Z|$(attest "$HEAD" grok)"
expect "(385-union-grok) grok reviewer is ineligible after grok attestation" "$d" same-vendor-reviewer failure 1

# Wrong login on an allowed SHA does not acquire Codex provenance; mixed sides fail.
d=$(fx_new 385wronglogin); fx_files "$d" src/app.ts; fx_commits "$d" "$GROK|$GROK|true|$MINI_SHA1"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(385-wrong-login) allowed SHA under grok login is grok, not Codex" "$d" pass success 0
expect_av "(385-wrong-login)" '["grok"]'
d=$(fx_new 385stranger); fx_commits "$d" "stranger|stranger|true|$MINI_SHA1"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(385-unlisted-login) allowed SHA under unlisted login is unresolved" "$d" identity-unresolved failure 1
d=$(fx_new 385noc); fx_commits "$d" "$MINI|-|true|$MINI_SHA1"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(385-no-committer) Mini author with missing committer fails" "$d" identity-unresolved failure 1
d=$(fx_new 385noa); fx_commits "$d" "-|$MINI|true|$MINI_SHA1"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(385-no-author) Mini committer with missing author fails" "$d" identity-unresolved failure 1
d=$(fx_new 385mix); fx_commits "$d" "$MINI|stranger|true|$MINI_SHA1"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(385-unrelated-committer) Mini author with unrelated committer fails" "$d" identity-unresolved failure 1
d=$(fx_new 385mix2); fx_commits "$d" "stranger|$MINI|true|$MINI_SHA1"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
expect "(385-unrelated-author) Mini committer with unrelated author fails" "$d" identity-unresolved failure 1

# Unrestricted identities stay unrestricted; Mini record is pinned.
node -e '
const c=require(process.argv[1]);
const mini=c.identities.find((i)=>i.login==="aie-agent-lanes-mini[bot]");
const want=["5ced13878f802c5810bdf098b954e0759cb659e5","a36c6272560b785307c3b47d3f69e6be81ec2979"];
const pin=mini && mini.appSlug==="aie-agent-lanes-mini" && mini.appId===4603933 && mini.vendor==="codex"
  && JSON.stringify(mini.roles)==="[\"author\"]" && JSON.stringify(mini.authorCommits)===JSON.stringify(want)
  && Object.keys(mini).sort().join(",")==="appId,appSlug,authorCommits,login,roles,vendor";
const others=c.identities.filter((i)=>i!==mini);
const othersOk=others.every((i)=>!Object.prototype.hasOwnProperty.call(i,"authorCommits"));
const grok=c.identities.find((i)=>i.login==="aie-agent-lanes-grok[bot]");
const grokOk=grok && grok.vendor==="grok" && grok.appSlug==="aie-agent-lanes-grok" && grok.appId===4603934 && JSON.stringify(grok.roles)==="[\"author\",\"reviewer\"]";
const devin=c.identities.find((i)=>i.login==="devin-ai-integration[bot]");
const devinOk=devin && devin.vendor==="devin" && devin.appSlug==="devin-ai-integration" && devin.appId===811515 && JSON.stringify(devin.roles)==="[\"author\",\"reviewer\"]";
const cog=c.identities.find((i)=>i.login==="cognition-team");
const cogOk=cog && cog.vendor==="devin" && cog.appSlug===null && cog.appId===null && JSON.stringify(cog.roles)==="[\"author\"]";
const cr=c.identities.find((i)=>i.login==="coderabbitai[bot]");
const crOk=cr && cr.vendor==="coderabbit" && cr.appSlug==="coderabbitai" && cr.appId===347564 && JSON.stringify(cr.roles)==="[\"reviewer\"]";
const owner=c.identities.find((i)=>i.login==="mrhinkle");
const ownerOk=owner && owner.vendor==="owner" && owner.appSlug===null && owner.appId===null && JSON.stringify(owner.roles)==="[\"author\"]";
if(!(pin && othersOk && grokOk && devinOk && cogOk && crOk && ownerOk)) process.exit(1);
' "$CFG" && ok "(385-pin) Mini record and other identities pinned" || bad "(385-pin) Mini/other identity record mismatch"

# Malformed allowlists and incompatible vendor/role combinations fail config validation.
d=$(fx_new 385cfg); fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN|Bot|APPROVED|$HEAD|1|2026-09-04T10:00:00Z"
node -e 'const c=require(process.argv[1]); const m=c.identities.find(i=>i.login.includes("mini")); m.authorCommits=[]; process.stdout.write(JSON.stringify(c))' "$CFG" > "$ROOT/ac-empty.json"
expect "(385-cfg-empty) empty authorCommits" "$d" config-error failure 1 "$ROOT/ac-empty.json"
node -e 'const c=require(process.argv[1]); const m=c.identities.find(i=>i.login.includes("mini")); m.authorCommits=null; process.stdout.write(JSON.stringify(c))' "$CFG" > "$ROOT/ac-null.json"
expect "(385-cfg-null) null authorCommits" "$d" config-error failure 1 "$ROOT/ac-null.json"
node -e 'const c=require(process.argv[1]); const m=c.identities.find(i=>i.login.includes("mini")); m.authorCommits="nope"; process.stdout.write(JSON.stringify(c))' "$CFG" > "$ROOT/ac-str.json"
expect "(385-cfg-str) non-array authorCommits" "$d" config-error failure 1 "$ROOT/ac-str.json"
node -e 'const c=require(process.argv[1]); const m=c.identities.find(i=>i.login.includes("mini")); m.authorCommits=[m.authorCommits[0], m.authorCommits[0]]; process.stdout.write(JSON.stringify(c))' "$CFG" > "$ROOT/ac-dup.json"
expect "(385-cfg-dup) duplicate authorCommits" "$d" config-error failure 1 "$ROOT/ac-dup.json"
node -e 'const c=require(process.argv[1]); const m=c.identities.find(i=>i.login.includes("mini")); m.authorCommits=["5ced138"]; process.stdout.write(JSON.stringify(c))' "$CFG" > "$ROOT/ac-short.json"
expect "(385-cfg-short) short authorCommits SHA" "$d" config-error failure 1 "$ROOT/ac-short.json"
node -e 'const c=require(process.argv[1]); const m=c.identities.find(i=>i.login.includes("mini")); m.authorCommits=[m.authorCommits[0].toUpperCase()]; process.stdout.write(JSON.stringify(c))' "$CFG" > "$ROOT/ac-up.json"
expect "(385-cfg-upper) uppercase authorCommits SHA" "$d" config-error failure 1 "$ROOT/ac-up.json"
node -e 'const c=require(process.argv[1]); const m=c.identities.find(i=>i.login.includes("mini")); m.authorCommits=[1]; process.stdout.write(JSON.stringify(c))' "$CFG" > "$ROOT/ac-num.json"
expect "(385-cfg-nonstring) nonstring authorCommits entry" "$d" config-error failure 1 "$ROOT/ac-num.json"
node -e 'const c=require(process.argv[1]); const g=c.identities.find(i=>i.login.includes("grok")); g.authorCommits=["5ced13878f802c5810bdf098b954e0759cb659e5"]; process.stdout.write(JSON.stringify(c))' "$CFG" > "$ROOT/ac-rev.json"
expect "(385-cfg-reviewer) authorCommits on reviewer-capable identity" "$d" config-error failure 1 "$ROOT/ac-rev.json"
node -e 'const c=require(process.argv[1]); const o=c.identities.find(i=>i.login==="mrhinkle"); o.authorCommits=["5ced13878f802c5810bdf098b954e0759cb659e5"]; process.stdout.write(JSON.stringify(c))' "$CFG" > "$ROOT/ac-own.json"
expect "(385-cfg-owner) authorCommits on owner identity" "$d" config-error failure 1 "$ROOT/ac-own.json"
node -e 'const c=require(process.argv[1]); const cr=c.identities.find(i=>i.login.includes("coderabbit")); cr.roles=["author"]; cr.authorCommits=["5ced13878f802c5810bdf098b954e0759cb659e5"]; process.stdout.write(JSON.stringify(c))' "$CFG" > "$ROOT/ac-cr.json"
expect "(385-cfg-coderabbit) authorCommits on coderabbit vendor" "$d" config-error failure 1 "$ROOT/ac-cr.json"

echo "# owner out of the loop (Mark 2026-10-08, D-014): relaxed identity everywhere; former carve-outs are review-only"
set_msg() { node -e 'const fs=require("fs");const p=process.argv[1];const j=JSON.parse(fs.readFileSync(p,"utf8"));j[Number(process.argv[2])].commit.message=process.argv[3];fs.writeFileSync(p,JSON.stringify(j));' "$1/commits.json" "$2" "$3"; }
DEVIN_OK="$DEVIN|Bot|APPROVED|$HEAD|1|2026-10-05T10:00:00Z"
TRAILER_GROK=$'fix: thing\n\nAgent-Vendor: grok\nSigned-off-by: Mark Hinkle <maintainer@example.com>'
d=$(fx_new cg1); fx_commits "$d" "$GROK|$GROK|false"; fx_files "$d" docs/guide.md scripts/digest.sh; fx_reviews "$d" "$DEVIN_OK"
expect "(cg1) unsigned lane bot, non-carve-out files, devin APPROVE" "$d" pass success 0; expect_av "(cg1)" '["grok"]'
d=$(fx_new cg2); fx_commits "$d" "$GROK|$GROK|false"; fx_files "$d" docs/guide.md AGENTS.md; fx_reviews "$d" "$DEVIN_OK"
expect "(cg2) unsigned lane bot touching AGENTS.md is cleared by cross-vendor review alone (D-014)" "$d" pass success 0; expect_detail "(cg2)" "touches:AGENTS.md"
d=$(fx_new cg3); fx_commits "$d" "$GROK|$GROK|false"; fx_reviews "$d" "$DEVIN_OK"
expect "(cg3) unknown file list no longer tightens identity (D-014)" "$d" pass success 0
d=$(fx_new cg4); fx_commits "$d" "$OWNER|$OWNER|false"; set_msg "$d" 0 "$TRAILER_GROK"; fx_files "$d" scripts/claim.sh; fx_reviews "$d" "$DEVIN_OK"
expect "(cg4) owner-identity commit with Agent-Vendor: grok trailer" "$d" pass success 0; expect_av "(cg4)" '["grok"]'
d=$(fx_new cg5); fx_commits "$d" "$OWNER|$OWNER|false"; set_msg "$d" 0 "$TRAILER_GROK"; fx_files "$d" scripts/claim.sh; fx_reviews "$d" "$GROK|Bot|APPROVED|$HEAD|1|2026-10-05T10:00:00Z"
expect "(cg5) trailer vendor still bars a same-vendor reviewer" "$d" same-vendor-reviewer failure 1
d=$(fx_new cg6); fx_commits "$d" "$OWNER|$OWNER|false"; set_msg "$d" 0 "fix: no trailer"; fx_files "$d" scripts/claim.sh; fx_reviews "$d" "$DEVIN_OK"
expect "(cg6) owner-identity commit without a trailer, non-independent reviewer" "$d" identity-unresolved failure 1; expect_detail "(cg6)" "mrhinkle:owner-unvendored"
d=$(fx_new cg7); fx_commits "$d" "$OWNER|$OWNER|false"; set_msg "$d" 0 "$TRAILER_GROK"; fx_files "$d" scripts/claim.sh prisma/migrations/20261005/migration.sql; fx_reviews "$d" "$DEVIN_OK"
expect "(cg7) schema/migration path is review-only (D-014)" "$d" pass success 0; expect_detail "(cg7)" "touches:prisma/migrations"
d=$(fx_new cg8); fx_commits "$d" "$OWNER|$OWNER|false"; set_msg "$d" 0 "$TRAILER_GROK"; fx_files "$d" .github/workflows/pr-review-evidence.yml; fx_reviews "$d" "$DEVIN_OK"
expect "(cg8) control-plane workflow is review-only (D-014)" "$d" pass success 0
d=$(fx_new cg9); fx_commits "$d" "$GROK|$GROK|false"; fx_files "$d" src/billing/invoice.ts; fx_reviews "$d" "$DEVIN_OK"
expect "(cg9) billing path is review-only (D-014)" "$d" pass success 0
for f in CLAUDE.md apps/x/AGENTS.md .grok/settings.json .codex/config.toml .agents/gate.json config/review-evidence.v1.json config/policy/candidates/gibson-core-v1.candidate.json scripts/pr-review-evidence.mjs src/lib/stripe-client.ts src/lib/api-key.ts .env.local db/schema.prisma db/seed.sql src/checkout/page.tsx; do
  d=$(fx_new "cgx-$(printf '%s' "$f" | tr '/.' '__')"); fx_commits "$d" "$GROK|$GROK|false"; fx_files "$d" "$f"; fx_reviews "$d" "$DEVIN_OK"
  expect "(cgx) former carve-out $f is review-only (D-014)" "$d" pass success 0
done
d=$(fx_new cg10); fx_commits "$d" "some-bot[bot]|some-bot[bot]|false"; fx_files "$d" docs/guide.md; fx_reviews "$d" "$DEVIN_OK"
expect "(cg10) unlisted bot is never relaxed" "$d" identity-unresolved failure 1
d=$(fx_new cg11); fx_commits "$d" "$DEVIN|$DEVIN|false"; fx_files "$d" docs/guide.md; fx_reviews "$d" "$CR|Bot|APPROVED|$HEAD|1|2026-10-05T10:00:00Z"
expect "(cg11) only aie-agent-lanes-* bots are relaxed when unsigned" "$d" identity-unresolved failure 1
d=$(fx_new cg12); fx_commits "$d" "$MINI|$MINI|false"; fx_files "$d" docs/guide.md; fx_reviews "$d" "$DEVIN_OK"
expect "(cg12) authorCommits restriction still precedes relaxation" "$d" identity-unresolved failure 1; expect_detail "(cg12)" "commit-not-allowed"
d=$(fx_new cg13); fx_commits "$d" "$GROK|$GROK|false"; fx_files "$d" AGENTS.md; fx_reviews "$d" "$DEVIN_OK"; fx_comments "$d" "$OWNER|OWNER|-|0|9|2026-10-05T11:00:00Z|$(attest "$HEAD" grok)"
expect "(cg13) an owner attestation is still honoured as an identity statement" "$d" pass success 0
HUMAN="dmessing"   # listed in the shipped config since #459 (vendor human, author only)
d=$(fx_new cgh1); fx_commits "$d" "$HUMAN|$HUMAN|false"; fx_files "$d" ci/gibson-gate.yml; fx_reviews "$d" "$DEVIN_OK"
expect "(cgh1) listed human author, unsigned commit, devin APPROVE => pass (D-014; #459)" "$d" pass success 0; expect_av "(cgh1)" '["human"]'
d=$(fx_new cgh2); fx_commits "$d" "$HUMAN|$HUMAN|false"; fx_files "$d" ci/gibson-gate.yml
expect "(cgh2) listed human author without any review stays pending" "$d" no-receipt-at-head pending 0
d=$(fx_new cgh3); fx_commits "$d" "someone-unlisted|someone-unlisted|false"; fx_files "$d" ci/gibson-gate.yml; fx_reviews "$d" "$DEVIN_OK"
expect "(cgh3) unlisted human login is still unresolved" "$d" identity-unresolved failure 1
d=$(fx_new cg14); fx_commits "$d" "$OWNER|$OWNER|false"; set_msg "$d" 0 $'x\n\nAgent-Vendor: owner'; fx_files "$d" docs/guide.md; fx_reviews "$d" "$DEVIN_OK"
expect "(cg14) a non-author trailer vendor does not resolve" "$d" identity-unresolved failure 1
d=$(fx_new cg15); fx_commits "$d" "$GROK|$GROK|false" "$OWNER|$OWNER|false"; set_msg "$d" 1 $'y\n\nAgent-Vendor: claude'; fx_files "$d" docs/guide.md; fx_reviews "$d" "$DEVIN_OK"
expect "(cg15) mixed lane bot + trailer commits union vendors" "$d" pass success 0; expect_av "(cg15)" '["grok","claude"]'

echo "# owner out of the loop, part 2: no head requires the owner; the file class is reported, never gated"
INDEP='aie-independent-review[bot]'
INDEP_PASS="$INDEP|NONE|aie-independent-review|5189740|7|2026-10-05T10:30:00Z|$(receipt "$HEAD" pass)"
INDEP_FAIL="$INDEP|NONE|aie-independent-review|5189740|7|2026-10-05T10:30:00Z|$(receipt "$HEAD" fail)"
d=$(fx_new og1); fx_commits "$d" "$GROK"; fx_files "$d" docs/guide.md AGENTS.md; fx_reviews "$d" "$DEVIN_OK"
expect "(og1) GitHub-signed commits on a former carve-out pass on cross-vendor review (D-014)" "$d" pass success 0; expect_detail "(og1)" "touches:AGENTS.md"
d=$(fx_new og2); fx_commits "$d" "$GROK"; fx_files "$d" AGENTS.md; fx_reviews "$d" "$DEVIN_OK"; fx_comments "$d" "$OWNER|OWNER|-|0|9|2026-10-05T11:00:00Z|$(attest "$HEAD" grok)"
expect "(og2) former carve-out + owner attestation + cross-vendor review still passes" "$d" pass success 0
d=$(fx_new og2b); fx_commits "$d" "$GROK"; fx_files "$d" AGENTS.md; fx_comments "$d" "$OWNER|OWNER|-|0|9|2026-10-05T11:00:00Z|$(attest "$HEAD" grok)"
expect "(og2b) owner attestation alone is not a review" "$d" no-receipt-at-head pending 0
d=$(fx_new og2c); fx_commits "$d" "$GROK"; fx_files "$d" AGENTS.md; fx_reviews "$d" "$DEVIN_OK"; fx_comments "$d" "$OWNER|OWNER|-|0|9|2026-10-05T11:00:00Z|$(attest "$PREV" grok)"
expect "(og2c) an attestation at another head is irrelevant; the review alone passes (D-014)" "$d" pass success 0
d=$(fx_new og3); fx_commits "$d" "$GROK"; fx_reviews "$d" "$DEVIN_OK"
expect "(og3) unknown file list passes on cross-vendor review; nothing to owner-gate (D-014)" "$d" pass success 0
for f in config/pr-size.v1.json scripts/pr-size.mjs scripts/check-active-work.mjs scripts/policy-manifest.mjs scripts/contract-authority.mjs scripts/lib/authority-config-canonical.mjs scripts/loop-fleet.sh docs/14-human-gates.md .claude/settings.json .github/workflows/gibson-self-gate.yml config/policy/role-contracts.v1.json src/payments/refund.ts api/stripe-webhook.ts supabase/migrations/001_init.sql; do
  d=$(fx_new "og4-$(printf '%s' "$f" | tr '/.' '__')"); fx_commits "$d" "$GROK"; fx_files "$d" "$f"; fx_reviews "$d" "$DEVIN_OK"
  expect "(og4) former owner-required $f is review-only (D-014)" "$d" pass success 0
done
for f in scripts/tests/run-all.sh docs/guide.md docs/06-quality-gates.md scripts/digest.sh scripts/tests/digest.test.sh config/backlog-health.v1.json playbooks/builder.md skills/gibson/SKILL.md src/auth/session.ts src/lib/consent-banner.tsx templates/fleet/README.md; do
  d=$(fx_new "og5-$(printf '%s' "$f" | tr '/.' '__')"); fx_commits "$d" "$GROK"; fx_files "$d" "$f"; fx_reviews "$d" "$DEVIN_OK"
  expect "(og5) delegated $f" "$d" pass success 0
done
d=$(fx_new og6); fx_commits "$d" "$OWNER|$OWNER|false"; set_msg "$d" 0 "fix: no trailer"; fx_files "$d" docs/guide.md; fx_comments "$d" "$INDEP_PASS"
expect "(og6) trailerless owner commit cleared by the independent reviewer" "$d" pass success 0; expect_av "(og6)" '[]'
d=$(fx_new og7); fx_commits "$d" "$OWNER|$OWNER|false"; set_msg "$d" 0 "fix: no trailer"; fx_files "$d" docs/guide.md; fx_comments "$d" "$INDEP_FAIL"
expect "(og7) independent fail on a trailerless owner commit" "$d" changes-requested failure 1
d=$(fx_new og8); fx_commits "$d" "$OWNER|$OWNER|false"; set_msg "$d" 0 "fix: no trailer"; fx_files "$d" docs/guide.md; fx_comments "$d" "$INDEP_PASS"; fx_reviews "$d" "$DEVIN|Bot|CHANGES_REQUESTED|$HEAD|1|2026-10-05T10:00:00Z"
expect "(og8) a cross-vendor fail still blocks an unvendored head" "$d" changes-requested failure 1
d=$(fx_new og9); fx_commits "$d" "$OWNER|$OWNER|false"; set_msg "$d" 0 "fix: no trailer"; fx_files "$d" docs/guide.md AGENTS.md; fx_comments "$d" "$INDEP_PASS"
expect "(og9) independent review clears a trailerless owner commit on a former carve-out (D-014)" "$d" pass success 0
d=$(fx_new og10); fx_commits "$d" "$GROK"; fx_files "$d" scripts/digest.sh; fx_comments "$d" "$INDEP_PASS"
expect "(og10) independent reviewer is eligible for any author vendor" "$d" pass success 0
d=$(fx_new og11); fx_commits "$d" "$OWNER|$OWNER|false"; set_msg "$d" 0 "fix: no trailer"; fx_files "$d" docs/guide.md; fx_comments "$d" "$INDEP|NONE|aie-independent-review|999|7|2026-10-05T10:30:00Z|$(receipt "$HEAD" pass)"
expect "(og11) independent receipt from the wrong App id is not evidence" "$d" identity-unresolved failure 1
DEP='dependabot[bot]'   # listed (vendor human, author only) so a Dependabot head can reach a reviewer instead of failing closed
d=$(fx_new dep1); fx_commits "$d" "$DEP|web-flow|true"; fx_files "$d" .github/workflows/eval-gate.yml; fx_reviews "$d" "$DEVIN_OK"
expect "(dep1) GitHub-signed Dependabot commit + cross-vendor APPROVE => pass" "$d" pass success 0; expect_av "(dep1)" '["human"]'
d=$(fx_new dep2); fx_commits "$d" "$DEP|web-flow|true"; fx_files "$d" .github/workflows/eval-gate.yml
expect "(dep2) a listed Dependabot author is not itself a review: still pending" "$d" no-receipt-at-head pending 0
d=$(fx_new dep3); fx_commits "$d" "$DEP|web-flow|true" "$OWNER|$OWNER|false"; set_msg "$d" 1 "fix: no trailer"; fx_files "$d" .github/workflows/eval-gate.yml; fx_comments "$d" "$INDEP_PASS"
expect "(dep3) Dependabot + trailerless owner commit (the #768 shape) cleared by the independent reviewer" "$d" pass success 0
d=$(fx_new dep4); fx_commits "$d" "$DEP|web-flow|true" "$OWNER|$OWNER|false"; set_msg "$d" 1 "fix: no trailer"; fx_files "$d" .github/workflows/eval-gate.yml; fx_reviews "$d" "$DEVIN_OK"
expect "(dep4) listing Dependabot does not relax the owner-unvendored rule" "$d" identity-unresolved failure 1; expect_detail "(dep4)" "mrhinkle:owner-unvendored"
d=$(fx_new dep5); fx_commits "$d" "$DEP|web-flow|true"; fx_files "$d" docs/guide.md; fx_reviews "$d" "$DEP|Bot|APPROVED|$HEAD|1|2026-10-05T10:00:00Z"
expect "(dep5) Dependabot has no reviewer role: its own APPROVE is not evidence" "$d" no-receipt-at-head pending 0
for lookalike in 'dependabot-preview[bot]' 'dependabot[bot]x' 'dependabot'; do
  d=$(fx_new "dep6-$lookalike"); fx_commits "$d" "$lookalike|web-flow|true"; fx_files "$d" docs/guide.md; fx_reviews "$d" "$DEVIN_OK"
  expect "(dep6) look-alike author $lookalike stays unresolved" "$d" identity-unresolved failure 1
done
# GitHub user logins `claude` and `codex` (author only). Not the lane bots or chatgpt-codex-connector[bot].
CLAUDE_USER=claude
CODEX_USER=codex
d=$(fx_new cu1); fx_commits "$d" "$CLAUDE_USER|$CLAUDE_USER|true"; fx_files "$d" scripts/review-findings-lint.mjs; fx_reviews "$d" "$DEVIN_OK"
expect "(cu1) GitHub-signed claude login + cross-vendor APPROVE => pass" "$d" pass success 0; expect_av "(cu1)" '["claude"]'
d=$(fx_new cu2); fx_commits "$d" "$CLAUDE_USER|$CLAUDE_USER|true"; fx_files "$d" scripts/review-findings-lint.mjs
expect "(cu2) a listed claude author is not itself a review: still pending" "$d" no-receipt-at-head pending 0
d=$(fx_new cu3); fx_commits "$d" "$CLAUDE_USER|$CLAUDE_USER|true"; fx_files "$d" scripts/review-findings-lint.mjs; fx_reviews "$d" "$CLAUDE_USER|User|APPROVED|$HEAD|1|2026-12-06T10:00:00Z"
expect "(cu3) claude has no reviewer role: its own APPROVE is not evidence" "$d" no-receipt-at-head pending 0
d=$(fx_new cu4); fx_commits "$d" "$CLAUDE_USER|$CLAUDE_USER|true" "$OWNER|$OWNER|false"; set_msg "$d" 1 "$TRAILER_GROK"; fx_files "$d" scripts/review-findings-lint.mjs; fx_reviews "$d" "$DEVIN_OK"
expect "(cu4) verified claude + grok-trailer owner commit (#762 shape) + cross-vendor APPROVE => pass" "$d" pass success 0; expect_av "(cu4)" '["claude","grok"]'
d=$(fx_new cxu1); fx_commits "$d" "$CODEX_USER|$CODEX_USER|false"; fx_files "$d" scripts/preview-url.sh; fx_reviews "$d" "$DEVIN_OK"
expect "(cxu1) unverified codex login without attestation stays unresolved" "$d" identity-unresolved failure 1; expect_detail "(cxu1)" "codex:unverified-unattested"
d=$(fx_new cxu2); fx_commits "$d" "$CODEX_USER|$CODEX_USER|false"; fx_files "$d" scripts/preview-url.sh; fx_reviews "$d" "$DEVIN_OK"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-12-06T09:00:00Z|$(attest "$HEAD" codex)"
expect "(cxu2) unverified codex login + owner attestation + cross-vendor APPROVE => pass" "$d" pass success 0; expect_av "(cxu2)" '["codex"]'
d=$(fx_new cxu4); fx_commits "$d" "$CLAUDE_USER|$CLAUDE_USER|true" "$CODEX_USER|$CODEX_USER|false" "$OWNER|$OWNER|false"; set_msg "$d" 2 "$TRAILER_GROK"; fx_files "$d" scripts/preview-url.sh; fx_reviews "$d" "$DEVIN_OK"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-12-06T09:00:00Z|$(attest "$HEAD" 'claude,codex')"
expect "(cxu4) #769 shape (verified claude, unverified codex, grok trailer) + attestation + cross-vendor APPROVE => pass" "$d" pass success 0; expect_av "(cxu4)" '["claude","codex","grok"]'
d=$(fx_new cxu5); fx_commits "$d" "$CLAUDE_USER|$CLAUDE_USER|true" "$CODEX_USER|$CODEX_USER|false" "$OWNER|$OWNER|false"; set_msg "$d" 2 "$TRAILER_GROK"; fx_files "$d" scripts/preview-url.sh; fx_reviews "$d" "$DEVIN_OK"
expect "(cxu5) #769 shape without attestation stays unresolved" "$d" identity-unresolved failure 1; expect_detail "(cxu5)" "codex:unverified-unattested"
d=$(fx_new cxu6); fx_commits "$d" "$CODEX_USER|$CODEX_USER|true"; fx_files "$d" scripts/preview-url.sh; fx_reviews "$d" "$CODEX_USER|User|APPROVED|$HEAD|1|2026-12-06T10:00:00Z"
expect "(cxu6) codex has no reviewer role: its own APPROVE is not evidence" "$d" no-receipt-at-head pending 0
for lookalike in 'claude[bot]' 'claude-bot' 'xclaude' 'codex[bot]' 'openai-codex'; do
  d=$(fx_new "cxu7-$lookalike"); fx_commits "$d" "$lookalike|$lookalike|true"; fx_files "$d" docs/guide.md; fx_reviews "$d" "$DEVIN_OK"
  expect "(cxu7) look-alike author $lookalike stays unresolved" "$d" identity-unresolved failure 1
done
# GitHub user login `cursoragent` (Cursor cloud agents; author only, vendor claude). Not the `cursor` review bot.
CURSOR_USER=cursoragent
d=$(fx_new cur1); fx_commits "$d" "$CURSOR_USER|$CURSOR_USER|true"; fx_files "$d" scripts/preview-url.sh; fx_reviews "$d" "$DEVIN_OK"
expect "(cur1) GitHub-signed cursoragent login + cross-vendor APPROVE => pass" "$d" pass success 0; expect_av "(cur1)" '["claude"]'
d=$(fx_new cur2); fx_commits "$d" "$CURSOR_USER|$CURSOR_USER|true"; fx_files "$d" scripts/preview-url.sh
expect "(cur2) a listed cursoragent author is not itself a review: still pending" "$d" no-receipt-at-head pending 0
d=$(fx_new cur3); fx_commits "$d" "$CURSOR_USER|$CURSOR_USER|true"; fx_files "$d" scripts/preview-url.sh; fx_reviews "$d" "$CURSOR_USER|User|APPROVED|$HEAD|1|2026-12-11T10:00:00Z"
expect "(cur3) cursoragent has no reviewer role: its own APPROVE is not evidence" "$d" no-receipt-at-head pending 0
d=$(fx_new cur4); fx_commits "$d" "$CURSOR_USER|$CURSOR_USER|false"; fx_files "$d" scripts/preview-url.sh; fx_reviews "$d" "$DEVIN_OK"
expect "(cur4) unverified cursoragent login without attestation stays unresolved" "$d" identity-unresolved failure 1; expect_detail "(cur4)" "cursoragent:unverified-unattested"
d=$(fx_new cur5); fx_commits "$d" "$CURSOR_USER|$CURSOR_USER|true"; fx_files "$d" scripts/preview-url.sh; fx_comments "$d" "$OWNER|MEMBER|-|0|9|2026-12-11T12:00:00Z|$(extreview "$HEAD" claude pass)"
expect "(cur5) cursoragent resolves to claude: a claude reviewer is same-vendor" "$d" same-vendor-reviewer failure 1
d=$(fx_new cur6); fx_commits "$d" "$CLAUDE_USER|$CLAUDE_USER|true" "$CODEX_USER|$CODEX_USER|false" "$OWNER|$OWNER|false" "$CURSOR_USER|$CURSOR_USER|true"; set_msg "$d" 2 "$TRAILER_GROK"; fx_files "$d" scripts/preview-url.sh; fx_reviews "$d" "$DEVIN_OK"; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-12-10T09:00:00Z|$(attest "$HEAD" 'claude,codex')"
expect "(cur6) #769 head shape (verified claude + cursoragent, unverified codex, grok trailer) + attestation + cross-vendor APPROVE => pass" "$d" pass success 0; expect_av "(cur6)" '["claude","codex","grok"]'
d=$(fx_new cur7); fx_commits "$d" "$CLAUDE_USER|$CLAUDE_USER|true" "$CODEX_USER|$CODEX_USER|false" "$OWNER|$OWNER|false" "$CURSOR_USER|$CURSOR_USER|true"; set_msg "$d" 2 "$TRAILER_GROK"; fx_files "$d" scripts/preview-url.sh; fx_reviews "$d" "$DEVIN_OK"
expect "(cur7) #769 head shape without attestation stays unresolved (unattested codex commit)" "$d" identity-unresolved failure 1; expect_detail "(cur7)" "codex:unverified-unattested"
for lookalike in 'cursoragent[bot]' 'cursor-agent' 'cursor' 'xcursoragent'; do
  d=$(fx_new "cur8-$lookalike"); fx_commits "$d" "$lookalike|$lookalike|true"; fx_files "$d" docs/guide.md; fx_reviews "$d" "$DEVIN_OK"
  expect "(cur8) look-alike author $lookalike stays unresolved" "$d" identity-unresolved failure 1
done
d=$(fx_new og12); fx_commits "$d" "$GROK"; fx_files "$d" docs/guide.md
for spec in 'i.roles=["author","reviewer"]' 'i.appId=null' 'i.appSlug=null' 'c.attestationVendors.push("independent")'; do
  node -e 'const c=require(process.argv[1]); const i=c.identities.find(x=>x.vendor==="independent"); eval(process.argv[2]); process.stdout.write(JSON.stringify(c))' "$CFG" "$spec" > "$ROOT/indep.json"
  expect "(og12) config rejects independent misuse: $spec" "$d" config-error failure 1 "$ROOT/indep.json"
done
d=$(fx_new og13); fx_commits "$d" "$GROK"; fx_files "$d" docs/guide.md; fx_comments "$d" "$OWNER|MEMBER|-|0|9|2026-10-05T11:00:00Z|$(printf '<!-- owner-attested-review:v1\\nhead-sha: %s\\nreviewer-vendor: independent\\nresult: pass\\n-->' "$HEAD")"
expect "(og13) the owner cannot countersign as the independent vendor" "$d" no-receipt-at-head pending 0

echo "# #470 / D-019 — Codex is a reviewer under its own App identity (chatgpt-codex-connector[bot]), never under the Mini author App"
CODEX_PASS="$CODEX|NONE|$CODEX_APP|$CODEX_APPID|21|2026-10-23T10:30:00Z|$(receipt "$HEAD" pass)"
CODEX_FAIL="$CODEX|NONE|$CODEX_APP|$CODEX_APPID|21|2026-10-23T10:30:00Z|$(receipt "$HEAD" fail)"
# Unverified GitHub user `codex` (author only) + attestation: the Codex reviewer App is same-vendor.
d=$(fx_new cxu3); fx_commits "$d" "codex|codex|false"; fx_files "$d" scripts/preview-url.sh; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-12-06T09:00:00Z|$(attest "$HEAD" codex)" "$CODEX_PASS"
expect "(cxu3) unverified codex login + attestation + Codex App pass is same-vendor" "$d" same-vendor-reviewer failure 1; expect_detail "(cxu3)" "chatgpt-codex-connector[bot](codex)"
TRAILER_CLAUDE=$'fix: thing\n\nAgent-Vendor: claude\nSigned-off-by: Mark Hinkle <maintainer@example.com>'
TRAILER_CODEX=$'fix: thing\n\nAgent-Vendor: codex\nSigned-off-by: Mark Hinkle <maintainer@example.com>'
# Shipped config shape: exactly one codex reviewer identity, reviewer-only, bound to the App by slug AND id, and not an author identity.
node -e 'const c=require(process.argv[1]); const r=c.identities.filter(i=>i.vendor==="codex"&&i.roles.includes("reviewer")); const a=c.identities.filter(i=>i.vendor==="codex"&&i.roles.includes("author"));
  const ok=r.length===1&&r[0].login==="chatgpt-codex-connector[bot]"&&r[0].appSlug==="chatgpt-codex-connector"&&r[0].appId===1144995&&r[0].roles.length===1&&a.length>=1&&a.every(x=>x.login!==r[0].login&&!x.roles.includes("reviewer"))&&JSON.stringify(c.ownerCountersignVendors)===JSON.stringify(["codex"]); process.exit(ok?0:1)' "$CFG" \
  && ok "(cx0) shipped config: one codex reviewer identity, reviewer-only, slug+id bound, distinct from every codex author identity; ownerCountersignVendors is exactly [codex]" || bad "(cx0) shipped config codex identities / ownerCountersignVendors are not shaped as D-019 requires"
# 1. A Codex reviewer pass on a claude-authored head resolves.
d=$(fx_new cx1); fx_commits "$d" "$OWNER|$OWNER|false"; set_msg "$d" 0 "$TRAILER_CLAUDE"; fx_files "$d" scripts/claim.sh; fx_comments "$d" "$CODEX_PASS"
expect "(cx1) claude-authored head (Agent-Vendor: claude) + Codex App receipt pass" "$d" pass success 0; expect_av "(cx1)" '["claude"]'; expect_detail "(cx1)" "chatgpt-codex-connector[bot]"
d=$(fx_new cx1b); fx_commits "$d" "$OWNER|$OWNER|false"; set_msg "$d" 0 "$TRAILER_CLAUDE"; fx_files "$d" scripts/claim.sh; fx_reviews "$d" "$CODEX|Bot|APPROVED|$HEAD|1|2026-10-23T10:30:00Z"
expect "(cx1b) claude-authored head + Codex formal APPROVED review" "$d" pass success 0
d=$(fx_new cx1c); fx_commits "$d" "$OWNER|$OWNER|false"; set_msg "$d" 0 "$TRAILER_CLAUDE"; fx_files "$d" scripts/claim.sh; fx_reviews "$d" "$CODEX|Bot|CHANGES_REQUESTED|$HEAD|1|2026-10-23T10:30:00Z"
expect "(cx1c) claude-authored head + Codex CHANGES_REQUESTED" "$d" changes-requested failure 1
d=$(fx_new cx1d); fx_commits "$d" "$OWNER|$OWNER|false"; set_msg "$d" 0 "$TRAILER_CLAUDE"; fx_files "$d" scripts/claim.sh; fx_comments "$d" "$CODEX_FAIL"
expect "(cx1d) claude-authored head + Codex App receipt fail" "$d" changes-requested failure 1
d=$(fx_new cx1e); fx_files "$d" src/app.ts; fx_commits "$d" "$GROK|$GROK|false"; fx_comments "$d" "$CODEX_PASS"
expect "(cx1e) grok lane-bot head + Codex App receipt pass (any non-codex author vendor)" "$d" pass success 0
# 2. On a codex-authored head the Codex reviewer is ineligible (same-vendor), whichever way codex authorship is established.
d=$(fx_new cx2); fx_files "$d" src/app.ts; fx_commits "$d" "$MINI|$MINI|true|$MINI_SHA1"; fx_comments "$d" "$CODEX_PASS"
expect "(cx2) Mini (codex author App) head + Codex App pass" "$d" same-vendor-reviewer failure 1; expect_detail "(cx2)" "chatgpt-codex-connector[bot](codex)"
d=$(fx_new cx2b); fx_commits "$d" "$OWNER|$OWNER|false"; set_msg "$d" 0 "$TRAILER_CODEX"; fx_files "$d" scripts/claim.sh; fx_comments "$d" "$CODEX_PASS"
expect "(cx2b) owner-identity commit with Agent-Vendor: codex + Codex App pass" "$d" same-vendor-reviewer failure 1; expect_av "(cx2b)" '["codex"]'
d=$(fx_new cx2c); fx_commits "$d" "$OWNER|$OWNER|false"; set_msg "$d" 0 "$TRAILER_CLAUDE"; fx_files "$d" scripts/claim.sh; fx_comments "$d" "$OWNER|MEMBER|-|0|5|2026-10-23T09:00:00Z|$(attest "$HEAD" codex)" "$CODEX_PASS"
expect "(cx2c) attestation unions codex into the author set → Codex App pass is same-vendor" "$d" same-vendor-reviewer failure 1
d=$(fx_new cx2d); fx_files "$d" src/app.ts; fx_commits "$d" "$OWNER|$OWNER|false" "$MINI|$MINI|true|$MINI_SHA1"; set_msg "$d" 0 "$TRAILER_CLAUDE"; fx_comments "$d" "$CODEX_PASS"
expect "(cx2d) mixed claude + codex commits → Codex App pass is same-vendor" "$d" same-vendor-reviewer failure 1
d=$(fx_new cx2e); fx_files "$d" src/app.ts; fx_commits "$d" "$MINI|$MINI|true|$MINI_SHA1"; fx_comments "$d" "$CODEX_FAIL"
expect "(cx2e) a same-vendor Codex FAIL on a codex head is still not a verdict (ineligible, not changes-requested)" "$d" same-vendor-reviewer failure 1
# 3. An unvendored commit: a Codex pass cannot clear it; the independent reviewer must pass too; a Codex fail still blocks.
d=$(fx_new cx3); fx_commits "$d" "$OWNER|$OWNER|false"; set_msg "$d" 0 "fix: no trailer"; fx_files "$d" docs/guide.md; fx_comments "$d" "$CODEX_PASS"
expect "(cx3) unvendored owner commit + Codex App pass alone" "$d" identity-unresolved failure 1; expect_detail "(cx3)" "owner-unvendored"
d=$(fx_new cx3b); fx_commits "$d" "$OWNER|$OWNER|false"; set_msg "$d" 0 "fix: no trailer"; fx_files "$d" docs/guide.md; fx_comments "$d" "$CODEX_PASS" "$INDEP_PASS"
expect "(cx3b) unvendored owner commit + Codex App pass + independent pass" "$d" pass success 0; expect_detail "(cx3b)" "aie-independent-review[bot]"
d=$(fx_new cx3c); fx_commits "$d" "$OWNER|$OWNER|false"; set_msg "$d" 0 "fix: no trailer"; fx_files "$d" docs/guide.md; fx_comments "$d" "$CODEX_FAIL" "$INDEP_PASS"
expect "(cx3c) unvendored owner commit + independent pass + Codex App FAIL → fail still blocks" "$d" changes-requested failure 1
d=$(fx_new cx3d); fx_commits "$d" "$OWNER|$OWNER|false"; set_msg "$d" 0 "fix: no trailer"; fx_files "$d" docs/guide.md; fx_comments "$d" "$CODEX_PASS" "$INDEP_FAIL"
expect "(cx3d) unvendored owner commit + Codex App pass + independent FAIL" "$d" changes-requested failure 1
# 4. Only the App-bound forms are evidence: wrong App id, no App, the author App, and Codex's native COMMENTED review are not.
d=$(fx_new cx4); fx_commits "$d" "$GROK"; fx_comments "$d" "$CODEX|NONE|$CODEX_APP|999|21|2026-10-23T10:30:00Z|$(receipt "$HEAD" pass)"
expect "(cx4) Codex receipt from the wrong App id" "$d" no-receipt-at-head pending 0
d=$(fx_new cx4b); fx_commits "$d" "$GROK"; fx_comments "$d" "$CODEX|NONE|-|0|21|2026-10-23T10:30:00Z|$(receipt "$HEAD" pass)"
expect "(cx4b) Codex receipt with performed_via_github_app null" "$d" no-receipt-at-head pending 0
d=$(fx_new cx4c); fx_commits "$d" "$GROK"; fx_comments "$d" "$CODEX|NONE|aie-agent-lanes-mini|4603933|21|2026-10-23T10:30:00Z|$(receipt "$HEAD" pass)"
expect "(cx4c) Codex login posting through the Mini author App is not the reviewer identity" "$d" no-receipt-at-head pending 0
d=$(fx_new cx4d); fx_commits "$d" "$GROK"; fx_reviews "$d" "$CODEX|Bot|COMMENTED|$HEAD|1|2026-10-23T10:30:00Z"; fx_comments "$d" "$CODEX|NONE|$CODEX_APP|$CODEX_APPID|21|2026-10-23T10:30:00Z|Codex Review: Didn't find any major issues. **Reviewed commit:** aaaaaaaaaa"
expect "(cx4d) Codex's native COMMENTED review + 'no major issues' summary is not evidence (no verdict, 10-char prefix)" "$d" no-receipt-at-head pending 0
d=$(fx_new cx4e); fx_commits "$d" "$GROK"; fx_reviews "$d" "$CODEX|User|APPROVED|$HEAD|1|2026-10-23T10:30:00Z"
expect "(cx4e) Codex login with user.type User is not the App" "$d" no-receipt-at-head pending 0
d=$(fx_new cx4f); fx_commits "$d" "$GROK"; fx_comments "$d" "$CODEX|NONE|$CODEX_APP|$CODEX_APPID|21|2026-10-23T10:30:00Z|$(receipt "$PREV" pass)"
expect "(cx4f) Codex receipt at a previous head" "$d" stale-head-only pending 0
d=$(fx_new cx4g); fx_commits "$d" "$GROK"; fx_comments "$d" "forged-codex-reviewer[bot]|NONE|$CODEX_APP|$CODEX_APPID|21|2026-10-23T10:30:00Z|$(receipt "$HEAD" pass)"
expect "(cx4g) unlisted forged login cannot borrow the Codex App slug and id" "$d" no-receipt-at-head pending 0
# 5. Config: the Mini author App can never gain the reviewer role (authorCommits ⇒ author-only), and a [bot] reviewer must keep its slug.
d=$(fx_new cx5); fx_commits "$d" "$GROK"; fx_files "$d" docs/guide.md
for spec in 'c.identities.find(i=>i.login==="aie-agent-lanes-mini[bot]").roles.push("reviewer")' 'c.identities.find(i=>i.login==="chatgpt-codex-connector[bot]").appSlug=null'; do
  node -e 'const c=require(process.argv[1]); eval(process.argv[2]); process.stdout.write(JSON.stringify(c))' "$CFG" "$spec" > "$ROOT/cx5.json"
  expect "(cx5) config rejects: $spec" "$d" config-error failure 1 "$ROOT/cx5.json"
done

echo "# #482 round 6 — a closed event is a full sweep; each write re-checks its own PR"
# Pending re-reads the event PR and skips the stamp when that PR is merged or
# closed. The open-PR listing still runs. publish() skips a row whose own PR
# is merged or closed, including a stale listing row, and still writes an open
# PR's own row. Crash-error re-reads the event PR and does not POST when it is merged.
CLOSED_MERGED="1=closed|2026-10-27T12:00:00Z"

for listing in empty stale; do
  : > "$ROOT/gh.log"; : > "$ROOT/summary"
  if [ "$listing" = "empty" ]; then
    list=''
  else
    list=$(printf '1 %s\n' "$HEAD")
  fi
  GH_LIST="$list" \
    envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
      GH_PR_STATES="$CLOSED_MERGED" \
      IS_SCHEDULE=false EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" \
      bash -e "$ROOT/pending.sh" >"$ROOT/pend.out" 2>&1
  prc=$?
  : > "$WD/results.jsonl"
  printf '0' > "$WD/sweep.rc"
  envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
    GH_PR_STATES="$CLOSED_MERGED" GH_FP="$FP" GH_CUR="" \
    IS_SCHEDULE=false EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" CANCELLED=false \
    bash -e "$ROOT/publish.sh" >"$ROOT/pub.out" 2>&1
  pubrc=$?
  shape_ok=0
  if [ "$listing" = "empty" ] && ! grep -q "^1 $HEAD$" "$WD/heads.txt"; then
    shape_ok=1
  fi
  if [ "$listing" = "stale" ] \
    && grep -q "^1 $HEAD$" "$WD/heads.txt" \
    && grep -q "PR #1 is merged/closed; review-evidence writes no status on it (#482)" "$ROOT/summary" \
    && grep -q "listed heads are merged/closed" "$ROOT/summary"; then
    shape_ok=1
  fi
  if [ "$prc" -eq 0 ] && [ "$pubrc" -eq 0 ] && [ "$shape_ok" -eq 1 ] && [ ! -s "$ROOT/gh.log" ] \
    && grep -q "PR #1 is merged/closed; no pending stamp (#482)" "$ROOT/summary" \
    && ! grep -q "no usable verdict" "$ROOT/pub.out" \
    && ! grep -q "failed closed" "$ROOT/pub.out" \
    && ! grep -q "NOT PUBLISHED" "$ROOT/pub.out"; then
    ok "#482: closed+merged, listing $listing, no sweep line for PR 1 → zero writes on the head, both rc 0"
  else
    bad "#482: closed+merged $listing: pending_rc=$prc publish_rc=$pubrc shape=$shape_ok log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary") pub=$(tr '\n' ' ' < "$ROOT/pub.out") heads=$(tr '\n' ' ' < "$WD/heads.txt")"
  fi
done

: > "$ROOT/gh.log"; : > "$ROOT/summary"
GH_LIST=$(printf '3 %s\n' "$H3") \
  envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
    GH_PR_STATES="$CLOSED_MERGED 3=open|" \
    IS_SCHEDULE=false EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" \
    bash -e "$ROOT/pending.sh" >"$ROOT/pend.out" 2>&1
prc=$?
printf '{"number":3,"headSha":"%s","state":"success","reason":"pass","description":"pass: devin","fingerprint":"%s"}\n' "$H3" "$FP" > "$WD/results.jsonl"
printf '0' > "$WD/sweep.rc"
envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
  GH_PR_STATES="$CLOSED_MERGED 3=open|" GH_FP="$FP" GH_CUR="" \
  IS_SCHEDULE=false EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" CANCELLED=false \
  bash -e "$ROOT/publish.sh" >"$ROOT/pub.out" 2>&1
pubrc=$?
if [ "$prc" -eq 0 ] && [ "$pubrc" -eq 0 ] \
  && grep -q "^$H3 success$" "$ROOT/gh.log" \
  && ! grep -q "^$HEAD " "$ROOT/gh.log" \
  && ! grep -q ' pending$' "$ROOT/gh.log" \
  && grep -q "^3 $H3$" "$WD/heads.txt" \
  && grep -q "^- PR 3 @ ${H3:0:7}: \`success\`" "$ROOT/summary" \
  && grep -q "PR #1 is merged/closed; no pending stamp (#482)" "$ROOT/summary"; then
  ok "#482: closed run publishes open PR 3 at a different head (full sweep, including a reopened PR)"
else
  bad "#482: closed publishes PR 3: pending_rc=$prc publish_rc=$pubrc log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary") pub=$(tr '\n' ' ' < "$ROOT/pub.out") heads=$(tr '\n' ' ' < "$WD/heads.txt")"
fi

: > "$ROOT/gh.log"; : > "$ROOT/summary"
envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
  GH_PR_STATES="$CLOSED_MERGED" \
  GH_CUR="pending|IN PROGRESS: re-evaluating review evidence for PR 1" \
  EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" \
  bash -e "$ROOT/recover.sh" >"$ROOT/rec.out" 2>&1
rec_rc=$?
if [ "$rec_rc" -eq 0 ] && [ ! -s "$ROOT/gh.log" ] \
  && grep -q "PR #1 is merged/closed; no crash-error stamp (#482)" "$ROOT/summary"; then
  ok "#482: closed event, live PR merged → crash-error does not POST"
else
  bad "#482: crash-error closed merged: rc=$rec_rc log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary") out=$(tr '\n' ' ' < "$ROOT/rec.out")"
fi

: > "$ROOT/gh.log"; : > "$ROOT/summary"
GH_LIST="$(printf '1 %s\n' "$HEAD")" \
  envrun env EVENT_ACTION=reopened EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD IS_SCHEDULE=false \
  bash -e "$ROOT/pending.sh" >/dev/null 2>&1
prc=$?
if [ "$prc" -eq 0 ] && grep -q "^$HEAD pending$" "$ROOT/gh.log" && grep -q "^1 $HEAD$" "$WD/heads.txt"; then
  ok "#482: reopened event stamps pending on the live head"
else
  bad "#482: reopened pending: rc=$prc log=$(tr '\n' ' ' < "$ROOT/gh.log") heads=$(tr '\n' ' ' < "$WD/heads.txt")"
fi
printf '{"number":1,"headSha":"%s","state":"success","reason":"pass","description":"pass: devin","fingerprint":"%s"}\n' "$HEAD" "$FP" > "$WD/results.jsonl"
: > "$ROOT/gh.log"; : > "$ROOT/summary"
GH_FP="$FP" envrun env EVENT_ACTION=reopened EVENT_PR_NUMBER=1 EVENT_HEAD_SHA=$HEAD CANCELLED=false \
  bash -e "$ROOT/publish.sh" >/dev/null 2>&1
pubrc=$?
if [ "$pubrc" -eq 0 ] && grep -q "^$HEAD success$" "$ROOT/gh.log" \
  && grep -q "^- PR 1 @ ${HEAD:0:7}: \`success\`" "$ROOT/summary"; then
  ok "#482: reopened event publishes the verdict on the live head"
else
  bad "#482: reopened publish: rc=$pubrc log=$(tr '\n' ' ' < "$ROOT/gh.log")"
fi

echo "# #482 — every event uses one non-cancelling concurrency group"
# A closed run is a normal full sweep in this group. If GitHub replaces a
# queued run with it, the sweep still evaluates every open PR.
conc_group=$(awk '
  $0 == "concurrency:" { c = 1; next }
  c && /^[^ ]/ { exit }
  c && /^  group: / { sub(/^  group: /, ""); print; exit }
' "$WF")
conc_cancel=$(awk '
  $0 == "concurrency:" { c = 1; next }
  c && /^[^ ]/ { exit }
  c && /^  cancel-in-progress: / { sub(/^  cancel-in-progress: /, ""); print; exit }
' "$WF")
if [ "$conc_group" = "pr-review-evidence-serialized" ] && [ "$conc_cancel" = "false" ] \
  && ! grep -q 'pr-review-evidence-closed' "$WF"; then
  ok "#482: every event uses pr-review-evidence-serialized; cancel-in-progress is false"
else
  bad "#482: concurrency group: group=${conc_group:-?} cancel=${conc_cancel:-?}"
fi
if grep -F -q "Every status write re-checks that its own PR is live open; a merged/closed PR's head is never written via that PR." "$WF" \
  && ! grep -q 'EVENT_ACTION' "$WF" \
  && ! grep -q 'EVENT_ACTION' "$ROOT/pending.sh" "$ROOT/publish.sh" "$ROOT/recover.sh"; then
  ok "#482: live-open invariant is the rule; EVENT_ACTION is unused"
else
  bad "#482: invariant comment missing or EVENT_ACTION still present"
fi

# A reopened run publishes success. The PR then merges. The closed run's live
# read sees merged, the open listing is empty, and the sweep has no line for
# that PR, so nothing is written after the success (#567). An open sibling is
# a different case: its own row is written above.
: > "$ROOT/gh.log"; : > "$ROOT/summary"
GH_LIST=$(printf '1 %s\n' "$HEAD") \
  envrun env -u GH_LIST_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_PR_STATE_FAIL \
    GH_PR_STATES="1=open|" EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" IS_SCHEDULE=false \
    bash -e "$ROOT/pending.sh" >/dev/null 2>&1
prc=$?
printf '{"number":1,"headSha":"%s","state":"success","reason":"pass","description":"pass: devin","fingerprint":"%s"}\n' "$HEAD" "$FP" > "$WD/results.jsonl"
printf '0' > "$WD/sweep.rc"
envrun env -u GH_LIST_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_PR_STATE_FAIL \
  GH_PR_STATES="1=open|" GH_FP="$FP" GH_CUR="" \
  EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" IS_SCHEDULE=false CANCELLED=false \
  bash -e "$ROOT/publish.sh" >/dev/null 2>&1
pubrc=$?
cp "$ROOT/gh.log" "$ROOT/gh.log.reopened"
: > "$WD/results.jsonl"
printf '0' > "$WD/sweep.rc"
GH_LIST='' \
  envrun env -u GH_LIST_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_PR_STATE_FAIL \
    GH_PR_STATES="$CLOSED_MERGED" EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" IS_SCHEDULE=false \
    bash -e "$ROOT/pending.sh" >/dev/null 2>&1
crc=$?
envrun env -u GH_LIST_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_PR_STATE_FAIL \
  GH_PR_STATES="$CLOSED_MERGED" GH_FP="$FP" GH_CUR="" \
  EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" IS_SCHEDULE=false CANCELLED=false \
  bash -e "$ROOT/publish.sh" >/dev/null 2>&1
cpub=$?
last_write=$(awk -v h="$HEAD" '$1 == h { last = $0 } END { print last }' "$ROOT/gh.log")
if [ "$prc" -eq 0 ] && [ "$pubrc" -eq 0 ] && [ "$crc" -eq 0 ] && [ "$cpub" -eq 0 ] \
  && [ "$last_write" = "$HEAD success" ] \
  && cmp -s "$ROOT/gh.log" "$ROOT/gh.log.reopened"; then
  ok "#482: a closed run after a reopened run leaves the reopened verdict as the last write on the head"
else
  bad "#482: closed-after-reopened: pending_rc=$prc publish_rc=$pubrc closed_pending_rc=$crc closed_publish_rc=$cpub last=${last_write:-?} log=$(tr '\n' ' ' < "$ROOT/gh.log")"
fi

echo "# #482 round 2 — a non-closed sweep does not publish after the PR merges"
# A schedule or comment sweep can POST after a PR merges. publish() re-reads
# that row's own PR and skips the write. A closed event uses the same check.
MERGED_AT="1=closed|2026-10-27T12:00:00Z"
: > "$ROOT/gh.log"; : > "$ROOT/summary"
printf '1 %s\n' "$HEAD" > "$WD/heads.txt"
: > "$WD/results.jsonl"
printf '0' > "$WD/sweep.rc"
envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
  GH_PR_STATES="$MERGED_AT" GH_FP="$FP" GH_CUR="" \
  IS_SCHEDULE=true EVENT_PR_NUMBER='' EVENT_HEAD_SHA='' CANCELLED=false EVENT_ACTION='' \
  bash -e "$ROOT/publish.sh" >"$ROOT/pub.out" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && [ ! -s "$ROOT/gh.log" ] \
  && grep -q "PR #1 is merged/closed; review-evidence writes no status on it (#482)" "$ROOT/summary"; then
  ok "#482: schedule, no verdict, live PR merged → no write on the head"
else
  bad "#482: schedule merged no-verdict: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary")"
fi

: > "$ROOT/gh.log"; : > "$ROOT/summary"
printf '1 %s\n' "$HEAD" > "$WD/heads.txt"
printf '{"number":1,"headSha":"%s","state":"failure","reason":"same-vendor-reviewer","description":"same-vendor-reviewer: grok"}\n' "$HEAD" > "$WD/results.jsonl"
printf '0' > "$WD/sweep.rc"
envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
  GH_PR_STATES="$MERGED_AT" GH_FP="$FP" GH_CUR="" \
  IS_SCHEDULE=false EVENT_PR_NUMBER=1 EVENT_HEAD_SHA='' CANCELLED=false EVENT_ACTION=created \
  bash -e "$ROOT/publish.sh" >"$ROOT/pub.out" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && [ ! -s "$ROOT/gh.log" ] \
  && grep -q "PR #1 is merged/closed; review-evidence writes no status on it (#482)" "$ROOT/summary" \
  && ! grep -q "failed closed" "$ROOT/pub.out"; then
  ok "#482: comment sweep, failure verdict, live PR merged → no write and not event_fail"
else
  bad "#482: comment merged failure: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log") out=$(tr '\n' ' ' < "$ROOT/pub.out")"
fi

: > "$ROOT/gh.log"; : > "$ROOT/summary"
printf '1 %s\n' "$HEAD" > "$WD/heads.txt"
: > "$WD/results.jsonl"
printf '0' > "$WD/sweep.rc"
envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
  GH_PR_STATES="1=open|" GH_FP="$FP" GH_CUR="" \
  IS_SCHEDULE=true EVENT_PR_NUMBER='' EVENT_HEAD_SHA='' CANCELLED=false EVENT_ACTION='' \
  bash -e "$ROOT/publish.sh" >"$ROOT/pub.out" 2>&1
rc=$?
if [ "$rc" -ne 0 ] && grep -q "^$HEAD failure$" "$ROOT/gh.log" \
  && ! grep -q "PR #1 is merged/closed" "$ROOT/summary"; then
  ok "#482: schedule, no verdict, live PR open → failure written (fail closed)"
else
  bad "#482: schedule open no-verdict: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log")"
fi

: > "$ROOT/gh.log"; : > "$ROOT/summary"
printf '1 %s\n' "$HEAD" > "$WD/heads.txt"
: > "$WD/results.jsonl"
printf '0' > "$WD/sweep.rc"
envrun env -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
  GH_PR_STATE_FAIL=1 GH_PR_STATES="$MERGED_AT" GH_FP="$FP" GH_CUR="" \
  IS_SCHEDULE=true EVENT_PR_NUMBER='' EVENT_HEAD_SHA='' CANCELLED=false EVENT_ACTION='' \
  bash -e "$ROOT/publish.sh" >"$ROOT/pub.out" 2>&1
rc=$?
if [ "$rc" -ne 0 ] && grep -q "^$HEAD failure$" "$ROOT/gh.log" \
  && ! grep -q "PR #1 is merged/closed" "$ROOT/summary"; then
  ok "#482: schedule, no verdict, live state read fails → failure written (unknown stays fail closed)"
else
  bad "#482: schedule state-read fail: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log")"
fi

: > "$ROOT/gh.log"; : > "$ROOT/summary"
printf '1 %s\n2 %s\n' "$HEAD" "$HEAD" > "$WD/heads.txt"
printf '{"number":1,"headSha":"%s","state":"failure","reason":"same-vendor-reviewer","description":"same-vendor-reviewer: grok"}\n{"number":2,"headSha":"%s","state":"success","reason":"pass","description":"pass: devin","fingerprint":"%s"}\n' "$HEAD" "$HEAD" "$FP" > "$WD/results.jsonl"
printf '0' > "$WD/sweep.rc"
envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
  GH_PR_STATES="$MERGED_AT 2=open|" GH_FP="$FP" GH_CUR="" \
  IS_SCHEDULE=true EVENT_PR_NUMBER='' EVENT_HEAD_SHA='' CANCELLED=false EVENT_ACTION='' \
  bash -e "$ROOT/publish.sh" >"$ROOT/pub.out" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && [ "$(grep -c "^$HEAD " "$ROOT/gh.log")" -eq 1 ] \
  && grep -q "^$HEAD success$" "$ROOT/gh.log" \
  && grep -q "PR #1 is merged/closed; review-evidence writes no status on it (#482)" "$ROOT/summary" \
  && grep -q "^- PR 2 @ ${HEAD:0:7}: \`success\`" "$ROOT/summary" \
  && ! grep -q "PR #2 is merged/closed" "$ROOT/summary"; then
  ok "#482: shared head — merged PR 1 skipped, open PR 2's verdict written"
else
  bad "#482: shared head: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary")"
fi

echo "# #482 round 3 — a queued non-closed event does not stamp its own row after its PR merges"
# The pending step re-reads the event PR before the stamp. Closed/merged:
# no row for that PR and no pending POST. Publish must not treat the closed
# head as a sweep gap or an event failure.
# Between the two steps the test stands in for the sweep (the node program is
# not these shell steps): an empty open list yields sweep.rc 0 and no lines.
no_gap_phrases() {
  ! grep -q "no usable verdict" "$1" && ! grep -q "failed closed" "$1" && ! grep -q "NOT PUBLISHED" "$1"
}

: > "$ROOT/gh.log"; : > "$ROOT/summary"
GH_LIST='' \
  envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
    GH_PR_STATES="$MERGED_AT" GH_FP="$FP" GH_CUR="" \
    IS_SCHEDULE=false EVENT_ACTION=synchronize EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" \
    bash -e "$ROOT/pending.sh" >"$ROOT/pend.out" 2>&1
prc=$?
: > "$WD/results.jsonl"
printf '0' > "$WD/sweep.rc"
envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
  GH_PR_STATES="$MERGED_AT" GH_FP="$FP" GH_CUR="" \
  IS_SCHEDULE=false EVENT_ACTION=synchronize EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" CANCELLED=false \
  bash -e "$ROOT/publish.sh" >"$ROOT/pub.out" 2>&1
pubrc=$?
if [ "$prc" -eq 0 ] && [ "$pubrc" -eq 0 ] && [ ! -s "$ROOT/gh.log" ] \
  && ! grep -q "^1 $HEAD$" "$WD/heads.txt" \
  && grep -q "PR #1 is merged/closed; no pending stamp (#482)" "$ROOT/summary" \
  && no_gap_phrases "$ROOT/pub.out"; then
  ok "#482: synchronize, live PR 1 merged, empty listing → no POST, both rc 0"
else
  bad "#482: merged empty listing: pending_rc=$prc publish_rc=$pubrc heads=$(tr '\n' ' ' < "$WD/heads.txt") log=$(tr '\n' ' ' < "$ROOT/gh.log") pub=$(tr '\n' ' ' < "$ROOT/pub.out")"
fi

: > "$ROOT/gh.log"; : > "$ROOT/summary"
GH_LIST="$(printf '1 %s\n' "$HEAD")" \
  envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
    GH_PR_STATES="1=open|" GH_FP="$FP" GH_CUR="" \
    IS_SCHEDULE=false EVENT_ACTION=synchronize EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" \
    bash -e "$ROOT/pending.sh" >"$ROOT/pend.out" 2>&1
prc=$?
printf '{"number":1,"headSha":"%s","state":"success","reason":"pass","description":"pass: devin","fingerprint":"%s"}\n' "$HEAD" "$FP" > "$WD/results.jsonl"
printf '0' > "$WD/sweep.rc"
envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
  GH_PR_STATES="1=open|" GH_FP="$FP" GH_CUR="" \
  IS_SCHEDULE=false EVENT_ACTION=synchronize EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" CANCELLED=false \
  bash -e "$ROOT/publish.sh" >"$ROOT/pub.out" 2>&1
pubrc=$?
if [ "$prc" -eq 0 ] && [ "$pubrc" -eq 0 ] \
  && [ "$(grep -c ' pending$' "$ROOT/gh.log")" -eq 1 ] \
  && grep -q "^$HEAD pending$" "$ROOT/gh.log" \
  && grep -q "^$HEAD success$" "$ROOT/gh.log" \
  && grep -q "^1 $HEAD$" "$WD/heads.txt" \
  && ! grep -q "no pending stamp" "$ROOT/summary" \
  && grep -q "^- PR 1 @ ${HEAD:0:7}: \`success\`" "$ROOT/summary"; then
  ok "#482: synchronize, live PR 1 open → pending stamped and the verdict written"
else
  bad "#482: open still stamps: pending_rc=$prc publish_rc=$pubrc log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary")"
fi

: > "$ROOT/gh.log"; : > "$ROOT/summary"
GH_LIST="$(printf '1 %s\n' "$HEAD")" \
  envrun env -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
    GH_PR_STATE_FAIL=1 GH_PR_STATES="$MERGED_AT" GH_FP="$FP" GH_CUR="" \
    IS_SCHEDULE=false EVENT_ACTION=synchronize EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" \
    bash -e "$ROOT/pending.sh" >"$ROOT/pend.out" 2>&1
prc=$?
printf '{"number":1,"headSha":"%s","state":"success","reason":"pass","description":"pass: devin","fingerprint":"%s"}\n' "$HEAD" "$FP" > "$WD/results.jsonl"
printf '0' > "$WD/sweep.rc"
envrun env -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
  GH_PR_STATE_FAIL=1 GH_PR_STATES="$MERGED_AT" GH_FP="$FP" GH_CUR="" \
  IS_SCHEDULE=false EVENT_ACTION=synchronize EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" CANCELLED=false \
  bash -e "$ROOT/publish.sh" >"$ROOT/pub.out" 2>&1
pubrc=$?
if [ "$prc" -eq 0 ] && [ "$pubrc" -eq 0 ] \
  && [ "$(grep -c "^$HEAD pending$" "$ROOT/gh.log" || true)" -eq 2 ] \
  && ! grep -q "^$HEAD success$" "$ROOT/gh.log" \
  && ! grep -q "no pending stamp" "$ROOT/summary" \
  && grep -q "^- PR 1 @ ${HEAD:0:7}: \`pending\` — UNVERIFIED: could not confirm PR #1 is open; re-evaluating on the next sweep (#482)" "$ROOT/summary"; then
  ok "#482: synchronize, live state read fails, success verdict → pending stamped and UNVERIFIED pending written (not success)"
else
  bad "#482: read-fail still stamps: pending_rc=$prc publish_rc=$pubrc log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary") pub=$(tr '\n' ' ' < "$ROOT/pub.out")"
fi

echo "# #482 round 4 — close after the pending stamp"
# The sibling's own row writes its verdict on the shared SHA. Without a
# sibling, the residual pending sits only on a closed PR's head, which
# gates nothing. PR 1 is open at the pending step's read and closed/merged
# at publish; PR 2 stays open. The gh stub logs "sha state" only, so a
# pending verdict is told apart from the IN PROGRESS stamp by a second
# write plus the description the publisher records in the step summary.
sha_status_lines() { grep -c "^$1 " "$ROOT/gh.log" || true; }
last_sha_status() { awk -v sha="$1" '$1 == sha { line = $0 } END { printf "%s", line }' "$ROOT/gh.log"; }

for rows in both no-pr1; do
  : > "$ROOT/gh.log"; : > "$ROOT/summary"
  GH_LIST="$(printf '1 %s\n2 %s\n' "$HEAD" "$HEAD")" \
    envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL -u HEADS_OUTCOME \
      GH_PR_STATES="1=open| 2=open|" GH_FP="$FP" GH_CUR="" \
      IS_SCHEDULE=false EVENT_ACTION=synchronize EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" \
      bash -e "$ROOT/pending.sh" >"$ROOT/pend.out" 2>&1
  prc=$?
  stamped=0
  if [ "$prc" -eq 0 ] && [ "$(sha_status_lines "$HEAD")" -eq 1 ] && [ "$(last_sha_status "$HEAD")" = "$HEAD pending" ]; then
    stamped=1
  fi
  if [ "$rows" = "both" ]; then
    printf '{"number":1,"headSha":"%s","state":"failure","reason":"same-vendor-reviewer","description":"same-vendor-reviewer: grok"}\n{"number":2,"headSha":"%s","state":"success","reason":"pass","description":"pass: devin","fingerprint":"%s"}\n' "$HEAD" "$HEAD" "$FP" > "$WD/results.jsonl"
  else
    printf '{"number":2,"headSha":"%s","state":"success","reason":"pass","description":"pass: devin","fingerprint":"%s"}\n' "$HEAD" "$FP" > "$WD/results.jsonl"
  fi
  printf '0' > "$WD/sweep.rc"
  envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL -u HEADS_OUTCOME \
    GH_PR_STATES="$MERGED_AT 2=open|" GH_FP="$FP" GH_CUR="" \
    IS_SCHEDULE=false EVENT_ACTION=synchronize EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" CANCELLED=false \
    bash -e "$ROOT/publish.sh" >"$ROOT/pub.out" 2>&1
  pubrc=$?
  last=$(last_sha_status "$HEAD")
  if [ "$stamped" -eq 1 ] && [ "$pubrc" -eq 0 ] && [ "$last" = "$HEAD success" ] \
    && grep -q "^- PR 2 @ ${HEAD:0:7}: \`success\`" "$ROOT/summary"; then
    ok "#482: PR 1 closes after its pending stamp; open sibling success is the last write on the shared SHA ($rows)"
  else
    bad "#482: sibling success ($rows): pending_rc=$prc publish_rc=$pubrc last=${last:-?} log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary") pub=$(tr '\n' ' ' < "$ROOT/pub.out")"
  fi
done

for rows in both no-pr1; do
  : > "$ROOT/gh.log"; : > "$ROOT/summary"
  GH_LIST="$(printf '1 %s\n2 %s\n' "$HEAD" "$HEAD")" \
    envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL -u HEADS_OUTCOME \
      GH_PR_STATES="1=open| 2=open|" GH_FP="$FP" GH_CUR="" \
      IS_SCHEDULE=false EVENT_ACTION=synchronize EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" \
      bash -e "$ROOT/pending.sh" >"$ROOT/pend.out" 2>&1
  prc=$?
  stamped=0
  if [ "$prc" -eq 0 ] && [ "$(sha_status_lines "$HEAD")" -eq 1 ] && [ "$(last_sha_status "$HEAD")" = "$HEAD pending" ]; then
    stamped=1
  fi
  if [ "$rows" = "both" ]; then
    printf '{"number":1,"headSha":"%s","state":"failure","reason":"same-vendor-reviewer","description":"same-vendor-reviewer: grok"}\n{"number":2,"headSha":"%s","state":"pending","reason":"no-receipt-at-head","description":"no-receipt-at-head"}\n' "$HEAD" "$HEAD" > "$WD/results.jsonl"
  else
    printf '{"number":2,"headSha":"%s","state":"pending","reason":"no-receipt-at-head","description":"no-receipt-at-head"}\n' "$HEAD" > "$WD/results.jsonl"
  fi
  printf '0' > "$WD/sweep.rc"
  envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL -u HEADS_OUTCOME \
    GH_PR_STATES="$MERGED_AT 2=open|" GH_FP="$FP" GH_CUR="" \
    IS_SCHEDULE=false EVENT_ACTION=synchronize EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" CANCELLED=false \
    bash -e "$ROOT/publish.sh" >"$ROOT/pub.out" 2>&1
  pubrc=$?
  n=$(sha_status_lines "$HEAD")
  last=$(last_sha_status "$HEAD")
  if [ "$stamped" -eq 1 ] && [ "$pubrc" -eq 0 ] && [ "$n" -ge 2 ] && [ "$last" = "$HEAD pending" ] \
    && grep -q "^- PR 2 @ ${HEAD:0:7}: \`pending\`" "$ROOT/summary" \
    && grep -q "no-receipt-at-head" "$ROOT/summary" \
    && ! grep -q "IN PROGRESS: re-evaluating review evidence" "$ROOT/summary"; then
    ok "#482: PR 1 closes after its pending stamp; open sibling pending verdict is a later write on the shared SHA ($rows)"
  else
    bad "#482: sibling pending ($rows): pending_rc=$prc publish_rc=$pubrc n=$n last=${last:-?} log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary") pub=$(tr '\n' ' ' < "$ROOT/pub.out")"
  fi
done

: > "$ROOT/gh.log"; : > "$ROOT/summary"
GH_LIST="$(printf '1 %s\n' "$HEAD")" \
  envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL -u HEADS_OUTCOME \
    GH_PR_STATES="1=open|" GH_FP="$FP" GH_CUR="" \
    IS_SCHEDULE=false EVENT_ACTION=synchronize EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" \
    bash -e "$ROOT/pending.sh" >"$ROOT/pend.out" 2>&1
prc=$?
printf '{"number":1,"headSha":"%s","state":"success","reason":"pass","description":"pass: devin","fingerprint":"%s"}\n' "$HEAD" "$FP" > "$WD/results.jsonl"
printf '0' > "$WD/sweep.rc"
envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL -u HEADS_OUTCOME \
  GH_PR_STATES="$MERGED_AT" GH_FP="$FP" GH_CUR="" \
  IS_SCHEDULE=false EVENT_ACTION=synchronize EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" CANCELLED=false \
  bash -e "$ROOT/publish.sh" >"$ROOT/pub.out" 2>&1
pubrc=$?
n=$(sha_status_lines "$HEAD")
last=$(last_sha_status "$HEAD")
if [ "$prc" -eq 0 ] && [ "$pubrc" -eq 0 ] && [ "$n" -eq 1 ] && [ "$last" = "$HEAD pending" ] \
  && grep -q "PR #1 is merged/closed; review-evidence writes no status on it (#482)" "$ROOT/summary"; then
  ok "#482: no sibling — pending stamp remains; publish writes nothing further on the closed PR head"
else
  bad "#482: no sibling: pending_rc=$prc publish_rc=$pubrc n=$n last=${last:-?} log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary") pub=$(tr '\n' ' ' < "$ROOT/pub.out")"
fi

echo "# #482 round 5 — unchanged status must not bypass the closed-PR check"
# Empty completed sweep, one listed head, live PR merged. The head is not the
# event head, so the churn-cap return is reachable. A current status that
# already equals the no-verdict failure must still be a closed-skip (rc 0,
# no POST), same as a status that does not match. Counting the match as a
# publish exits 1.
EMPTY_FAIL="failure|api-error: sweep produced no verdicts"
for cur in "$EMPTY_FAIL" "success|pass: devin"; do
  : > "$ROOT/gh.log"; : > "$ROOT/summary"
  printf '1 %s\n' "$HEAD" > "$WD/heads.txt"
  : > "$WD/results.jsonl"
  printf '0' > "$WD/sweep.rc"
  envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
    GH_PR_STATES="$MERGED_AT" GH_FP="$FP" GH_CUR="$cur" \
    IS_SCHEDULE=true EVENT_PR_NUMBER='' EVENT_HEAD_SHA='' CANCELLED=false EVENT_ACTION='' \
    bash -e "$ROOT/publish.sh" >"$ROOT/pub.out" 2>&1
  rc=$?
  if [ "$rc" -eq 0 ] && [ ! -s "$ROOT/gh.log" ] \
    && grep -q "PR #1 is merged/closed; review-evidence writes no status on it (#482)" "$ROOT/summary" \
    && grep -q "listed heads are merged/closed" "$ROOT/summary" \
    && grep -q "every listed head is merged/closed" "$ROOT/pub.out" \
    && ! grep -q "NOT PUBLISHED" "$ROOT/summary" \
    && ! grep -q "no verdicts and no known heads" "$ROOT/pub.out" \
    && ! grep -q "unchanged:" "$ROOT/pub.out"; then
    ok "#482: empty completed sweep, live PR 1 merged, current status [$cur] → closed-skip, no POST, rc 0"
  else
    bad "#482: empty sweep merged status [$cur]: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary") pub=$(tr '\n' ' ' < "$ROOT/pub.out")"
  fi
done

echo "# #482 round 5 — crash-error re-reads the event PR before any POST"
# synchronize for PR 1 at $HEAD. Current status is an open sibling's pending
# on the shared SHA. Merged → no error POST. Open, or a failed live read,
# still stamps error (fail closed).
SIBLING_PENDING="pending|IN PROGRESS: re-evaluating review evidence for PR 2"
: > "$ROOT/gh.log"; : > "$ROOT/summary"
envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
  GH_PR_STATES="$MERGED_AT" GH_CUR="$SIBLING_PENDING" \
  EVENT_ACTION=synchronize EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" \
  bash -e "$ROOT/recover.sh" >"$ROOT/rec.out" 2>&1
rec_rc=$?
if [ "$rec_rc" -eq 0 ] && [ ! -s "$ROOT/gh.log" ] \
  && grep -q "PR #1 is merged/closed; no crash-error stamp (#482)" "$ROOT/summary"; then
  ok "#482: synchronize, live PR 1 merged, sibling pending on the SHA → crash-error does not POST"
else
  bad "#482: crash-error merged: rc=$rec_rc log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary") out=$(tr '\n' ' ' < "$ROOT/rec.out")"
fi

: > "$ROOT/gh.log"; : > "$ROOT/summary"
envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
  GH_PR_STATES="1=open|" GH_CUR="$SIBLING_PENDING" \
  EVENT_ACTION=synchronize EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" \
  bash -e "$ROOT/recover.sh" >"$ROOT/rec.out" 2>&1
rec_rc=$?
if [ "$rec_rc" -eq 0 ] && grep -q "^$HEAD error$" "$ROOT/gh.log" \
  && ! grep -q "no crash-error stamp" "$ROOT/summary"; then
  ok "#482: synchronize, live PR 1 open, pending on the SHA → crash-error stamps error"
else
  bad "#482: crash-error open: rc=$rec_rc log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary")"
fi

: > "$ROOT/gh.log"; : > "$ROOT/summary"
envrun env -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
  GH_PR_STATE_FAIL=1 GH_PR_STATES="$MERGED_AT" GH_CUR="$SIBLING_PENDING" \
  EVENT_ACTION=synchronize EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" \
  bash -e "$ROOT/recover.sh" >"$ROOT/rec.out" 2>&1
rec_rc=$?
if [ "$rec_rc" -eq 0 ] && grep -q "^$HEAD error$" "$ROOT/gh.log" \
  && ! grep -q "no crash-error stamp" "$ROOT/summary"; then
  ok "#482: synchronize, live state read fails, pending on the SHA → crash-error stamps error (fail closed)"
else
  bad "#482: crash-error read-fail: rc=$rec_rc log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary")"
fi

echo "# #482 round 7 — bash -e: a normal nonzero from pr_live_closed must not abort the step"
# Actions invokes each run: block as `bash -e {0}`. pr_live_closed returns 1 for
# an open PR and 2 when the read fails. Both are normal, and both must still stamp.
: > "$ROOT/gh.log"; : > "$ROOT/summary"
GH_LIST="$(printf '1 %s\n' "$HEAD")" \
  envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL -u HEADS_OUTCOME \
    GH_PR_STATES="1=open|" \
    IS_SCHEDULE=false EVENT_ACTION=synchronize EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" \
    bash -e "$ROOT/pending.sh" >"$ROOT/pend.out" 2>&1
prc=$?
if [ "$prc" -eq 0 ] && grep -q "^$HEAD pending$" "$ROOT/gh.log" \
  && ! grep -q "no pending stamp" "$ROOT/summary"; then
  ok "#482: synchronize, live PR open, bash -e → pending stamped (return 1 is not an abort)"
else
  bad "#482: errexit open pending: rc=$prc log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary") out=$(tr '\n' ' ' < "$ROOT/pend.out")"
fi

: > "$ROOT/gh.log"; : > "$ROOT/summary"
GH_LIST="$(printf '1 %s\n' "$HEAD")" \
  envrun env -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL -u HEADS_OUTCOME \
    GH_PR_STATE_FAIL=1 GH_PR_STATES="1=open|" \
    IS_SCHEDULE=false EVENT_ACTION=synchronize EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" \
    bash -e "$ROOT/pending.sh" >"$ROOT/pend.out" 2>&1
prc=$?
if [ "$prc" -eq 0 ] && grep -q "^$HEAD pending$" "$ROOT/gh.log" \
  && ! grep -q "no pending stamp" "$ROOT/summary"; then
  ok "#482: synchronize, live read fails, bash -e → pending stamped (return 2 is not an abort)"
else
  bad "#482: errexit read-fail pending: rc=$prc log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary") out=$(tr '\n' ' ' < "$ROOT/pend.out")"
fi

: > "$ROOT/gh.log"; : > "$ROOT/summary"
envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL -u HEADS_OUTCOME \
  GH_PR_STATES="1=open|" GH_CUR="$SIBLING_PENDING" \
  EVENT_ACTION=synchronize EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" \
  bash -e "$ROOT/recover.sh" >"$ROOT/rec.out" 2>&1
rec_rc=$?
if [ "$rec_rc" -eq 0 ] && grep -q "^$HEAD error$" "$ROOT/gh.log" \
  && ! grep -q "no crash-error stamp" "$ROOT/summary"; then
  ok "#482: crash-error, live PR open, bash -e → error stamped (return 1 is not an abort)"
else
  bad "#482: errexit crash-error open: rc=$rec_rc log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary") out=$(tr '\n' ' ' < "$ROOT/rec.out")"
fi

: > "$ROOT/gh.log"; : > "$ROOT/summary"
envrun env -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL -u HEADS_OUTCOME \
  GH_PR_STATE_FAIL=1 GH_PR_STATES="1=open|" GH_CUR="$SIBLING_PENDING" \
  EVENT_ACTION=synchronize EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" \
  bash -e "$ROOT/recover.sh" >"$ROOT/rec.out" 2>&1
rec_rc=$?
if [ "$rec_rc" -eq 0 ] && grep -q "^$HEAD error$" "$ROOT/gh.log" \
  && ! grep -q "no crash-error stamp" "$ROOT/summary"; then
  ok "#482: crash-error, live read fails, bash -e → error stamped (return 2 is not an abort)"
else
  bad "#482: errexit crash-error read-fail: rc=$rec_rc log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary") out=$(tr '\n' ' ' < "$ROOT/rec.out")"
fi

echo "# #482 round 7 — a closed skip must not hide a failed pending step"
# HEADS_OUTCOME=failure means the pending step failed. An empty completed sweep
# whose listed heads are all closed is still a skip, and a skip must stay red.
: > "$ROOT/gh.log"; : > "$ROOT/summary"
printf '1 %s\n' "$HEAD" > "$WD/heads.txt"
: > "$WD/results.jsonl"
printf '0' > "$WD/sweep.rc"
envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
  GH_PR_STATES="$MERGED_AT" GH_FP="$FP" GH_CUR="failure|api-error: sweep produced no verdicts" \
  HEADS_OUTCOME=failure \
  IS_SCHEDULE=false EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" CANCELLED=false \
  bash -e "$ROOT/publish.sh" >"$ROOT/pub.out" 2>&1
rc=$?
if [ "$rc" -ne 0 ] && [ ! -s "$ROOT/gh.log" ] \
  && grep -q "pending stamp step FAILED" "$ROOT/summary" \
  && grep -q "PR #1 is merged/closed; review-evidence writes no status on it (#482)" "$ROOT/summary" \
  && grep -q "listed heads are merged/closed" "$ROOT/summary" \
  && ! grep -q "NOT PUBLISHED" "$ROOT/summary"; then
  ok "#482: HEADS_OUTCOME=failure + empty completed sweep + listed head closed → publish exits nonzero"
else
  bad "#482: post_fail closed-skip: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary") pub=$(tr '\n' ' ' < "$ROOT/pub.out")"
fi
# The other early exit 0 (no listed heads, sweep found nothing) has the same hole.
: > "$ROOT/gh.log"; : > "$ROOT/summary"
: > "$WD/heads.txt"
: > "$WD/results.jsonl"
printf '0' > "$WD/sweep.rc"
envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
  HEADS_OUTCOME=failure \
  IS_SCHEDULE=true EVENT_PR_NUMBER= EVENT_HEAD_SHA= CANCELLED=false \
  bash -e "$ROOT/publish.sh" >"$ROOT/pub.out" 2>&1
rc=$?
if [ "$rc" -ne 0 ] && [ ! -s "$ROOT/gh.log" ] \
  && grep -q "pending stamp step FAILED" "$ROOT/summary" \
  && grep -q "nothing to sweep" "$ROOT/summary"; then
  ok "#482: HEADS_OUTCOME=failure + empty completed sweep + no heads → publish exits nonzero"
else
  bad "#482: post_fail empty-queue: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary") pub=$(tr '\n' ' ' < "$ROOT/pub.out")"
fi

echo "# #482 round 8 — a failed live read must not publish success"
UNVERIFIED='UNVERIFIED: could not confirm PR #1 is open; re-evaluating on the next sweep (#482)'
# Cached success on the head. A non-event write would skip an unchanged
# success; a failed live read still posts UNVERIFIED pending.
CACHED_SUCCESS='success|pass: devin'

: > "$ROOT/gh.log"; : > "$ROOT/summary"
printf '1 %s\n' "$HEAD" > "$WD/heads.txt"
printf '{"number":1,"headSha":"%s","state":"success","reason":"pass","description":"pass: devin","fingerprint":"%s"}\n' "$HEAD" "$FP" > "$WD/results.jsonl"
printf '0' > "$WD/sweep.rc"
envrun env -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
  GH_PR_STATE_FAIL=1 GH_PR_STATES="1=open|" GH_FP="$FP" GH_CUR="$CACHED_SUCCESS" \
  IS_SCHEDULE=false EVENT_ACTION=synchronize EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" CANCELLED=false \
  bash -e "$ROOT/publish.sh" >"$ROOT/pub.out" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && [ "$(grep -c "^$HEAD pending$" "$ROOT/gh.log" || true)" -eq 1 ] \
  && ! grep -q "^$HEAD success$" "$ROOT/gh.log" \
  && grep -F -q -- "- PR 1 @ ${HEAD:0:7}: \`pending\` — $UNVERIFIED" "$ROOT/summary"; then
  ok "#482: synchronize, success verdict, live read fails → \$HEAD pending (UNVERIFIED), not success, rc 0"
else
  bad "#482: Q1 synchronize read-fail: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary") pub=$(tr '\n' ' ' < "$ROOT/pub.out")"
fi

: > "$ROOT/gh.log"; : > "$ROOT/summary"
printf '1 %s\n' "$HEAD" > "$WD/heads.txt"
printf '{"number":1,"headSha":"%s","state":"success","reason":"pass","description":"pass: devin","fingerprint":"%s"}\n' "$HEAD" "$FP" > "$WD/results.jsonl"
printf '0' > "$WD/sweep.rc"
envrun env -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
  GH_PR_STATE_FAIL=1 GH_PR_STATES="1=open|" GH_FP="$FP" GH_CUR="$CACHED_SUCCESS" \
  IS_SCHEDULE=true EVENT_PR_NUMBER= EVENT_HEAD_SHA= CANCELLED=false \
  bash -e "$ROOT/publish.sh" >"$ROOT/pub.out" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && [ "$(grep -c "^$HEAD pending$" "$ROOT/gh.log" || true)" -eq 1 ] \
  && ! grep -q "^$HEAD success$" "$ROOT/gh.log" \
  && grep -F -q -- "- PR 1 @ ${HEAD:0:7}: \`pending\` — $UNVERIFIED" "$ROOT/summary"; then
  ok "#482: schedule, success verdict, live read fails → \$HEAD pending (UNVERIFIED), not the cached success, rc 0"
else
  bad "#482: Q1 schedule read-fail: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary") pub=$(tr '\n' ' ' < "$ROOT/pub.out")"
fi

: > "$ROOT/gh.log"; : > "$ROOT/summary"
printf '1 %s\n' "$HEAD" > "$WD/heads.txt"
printf '{"number":1,"headSha":"%s","state":"success","reason":"pass","description":"pass: devin","fingerprint":"%s"}\n' "$HEAD" "$FP" > "$WD/results.jsonl"
printf '0' > "$WD/sweep.rc"
envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
  GH_PR_STATES="1=open|" GH_FP="$FP" GH_CUR="$CACHED_SUCCESS" \
  IS_SCHEDULE=false EVENT_ACTION=synchronize EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" CANCELLED=false \
  bash -e "$ROOT/publish.sh" >"$ROOT/pub.out" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && grep -q "^$HEAD success$" "$ROOT/gh.log" \
  && ! grep -q "^$HEAD pending$" "$ROOT/gh.log" \
  && ! grep -F -q "UNVERIFIED:" "$ROOT/summary"; then
  ok "#482: synchronize, success verdict, live read open → success written"
else
  bad "#482: Q1 open read: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary")"
fi

: > "$ROOT/gh.log"; : > "$ROOT/summary"
printf '1 %s\n' "$HEAD" > "$WD/heads.txt"
printf '{"number":1,"headSha":"%s","state":"failure","reason":"same-vendor-reviewer","description":"same-vendor-reviewer: grok"}\n' "$HEAD" > "$WD/results.jsonl"
printf '0' > "$WD/sweep.rc"
envrun env -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
  GH_PR_STATE_FAIL=1 GH_PR_STATES="1=open|" GH_FP="$FP" GH_CUR="" \
  IS_SCHEDULE=false EVENT_ACTION=synchronize EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" CANCELLED=false \
  bash -e "$ROOT/publish.sh" >"$ROOT/pub.out" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && grep -q "^$HEAD failure$" "$ROOT/gh.log" \
  && ! grep -q "^$HEAD pending$" "$ROOT/gh.log" \
  && ! grep -F -q "UNVERIFIED:" "$ROOT/summary" \
  && grep -q "^- PR 1 @ ${HEAD:0:7}: \`failure\`" "$ROOT/summary"; then
  ok "#482: synchronize, failure verdict, live read fails → failure written (non-success stays fail closed)"
else
  bad "#482: Q1 failure read-fail: rc=$rc log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary") pub=$(tr '\n' ' ' < "$ROOT/pub.out")"
fi

echo "# #482 round 10 — pair-dedupe heads.txt on the \"<n> <sha>\" pair"
# N2. The open listing still has closed PR 1 at $HEAD. The event is open
# PR 2 at the same sha. Pair dedupe records both rows. An empty completed
# sweep must fail closed on PR 2, not treat the only recorded row as closed
# and exit green.
: > "$ROOT/gh.log"; : > "$ROOT/summary"
GH_LIST=$(printf '1 %s\n' "$HEAD") \
  envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
    GH_PR_STATES="1=closed| 2=open|" \
    IS_SCHEDULE=false EVENT_PR_NUMBER=2 EVENT_HEAD_SHA="$HEAD" \
    bash -e "$ROOT/pending.sh" >"$ROOT/pend.out" 2>&1
prc=$?
rows_ok=0
if [ "$prc" -eq 0 ] && grep -qx "1 $HEAD" "$WD/heads.txt" && grep -qx "2 $HEAD" "$WD/heads.txt"; then
  rows_ok=1
fi
: > "$WD/results.jsonl"
printf '0' > "$WD/sweep.rc"
: > "$ROOT/gh.log"; : > "$ROOT/summary"
envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL \
  GH_PR_STATES="1=closed| 2=open|" GH_CUR="" \
  IS_SCHEDULE=false EVENT_ACTION=synchronize EVENT_PR_NUMBER=2 EVENT_HEAD_SHA="$HEAD" CANCELLED=false \
  bash -e "$ROOT/publish.sh" >"$ROOT/pub.out" 2>&1
pubrc=$?
if [ "$rows_ok" -eq 1 ] && [ "$pubrc" -ne 0 ] \
  && grep -qx "1 $HEAD" "$WD/heads.txt" && grep -qx "2 $HEAD" "$WD/heads.txt" \
  && grep -q "^$HEAD failure$" "$ROOT/gh.log" \
  && grep -F -q "on PR 2" "$ROOT/summary" \
  && ! grep -q "every listed head is merged/closed" "$ROOT/pub.out"; then
  ok "#482 N2: stale closed row 1 at \$HEAD does not hide the open event PR 2; empty sweep fails closed on PR 2"
else
  bad "#482 N2: rows_ok=$rows_ok pending_rc=$prc publish_rc=$pubrc log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary") pub=$(tr '\n' ' ' < "$ROOT/pub.out") heads=$(tr '\n' ' ' < "$WD/heads.txt") out=$(tr '\n' ' ' < "$ROOT/pend.out")"
fi

echo "# #482 round 12 — pair coverage, and UNVERIFIED pending when a closed event cannot list open PRs"
# G1. Both PRs are open on $HEAD. The sweep returns success only for PR 2.
# PR 2's write must not cover PR 1. PR 1 is the event PR, so the missing
# verdict fails closed (failure is the last write on $HEAD) and the job is red.
: > "$ROOT/gh.log"; : > "$ROOT/summary"
printf '1 %s\n2 %s\n' "$HEAD" "$HEAD" > "$WD/heads.txt"
printf '{"number":2,"headSha":"%s","state":"success","reason":"pass","description":"pass: devin","fingerprint":"%s"}\n' "$HEAD" "$FP" > "$WD/results.jsonl"
printf '0' > "$WD/sweep.rc"
envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL -u GH_LIST_FAIL -u HEADS_OUTCOME \
  GH_PR_STATES="1=open| 2=open|" GH_FP="$FP" GH_CUR="" \
  IS_SCHEDULE=false EVENT_ACTION=synchronize EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" CANCELLED=false \
  bash -e "$ROOT/publish.sh" >"$ROOT/pub.out" 2>&1
rc=$?
last=$(last_sha_status "$HEAD")
if [ "$rc" -ne 0 ] && [ "$last" = "$HEAD failure" ] \
  && grep -q "^$HEAD success$" "$ROOT/gh.log" \
  && grep -q "no usable verdict" "$ROOT/pub.out" \
  && grep -q "^- PR 1 @ ${HEAD:0:7}: \`failure\` — no verdict from the sweep" "$ROOT/summary" \
  && grep -q "^- PR 2 @ ${HEAD:0:7}: \`success\`" "$ROOT/summary"; then
  ok "#482: same SHA, both open, sweep only for PR 2 → PR 1 failure is the last write and the job is red"
else
  bad "#482: pair coverage: rc=$rc last=${last:-?} log=$(tr '\n' ' ' < "$ROOT/gh.log") summary=$(tr '\n' ' ' < "$ROOT/summary") pub=$(tr '\n' ' ' < "$ROOT/pub.out")"
fi

# G2. Closed event, live PR 1 merged, open-PR listing fails. Stamp UNVERIFIED
# pending on the event head (an open PR we cannot see may share it) and fail
# the step. A successful listing still skips the stamp (covered above).
: > "$ROOT/gh.log"; : > "$ROOT/summary"; : > "$ROOT/desc.log"
GH_LIST_FAIL=1 \
  envrun env -u GH_PR_STATE_FAIL -u GH_POST_FAIL -u GH_GET_FAIL \
    GH_DESC_LOG="$ROOT/desc.log" GH_PR_STATES="$MERGED_AT" \
    IS_SCHEDULE=false EVENT_ACTION=closed EVENT_PR_NUMBER=1 EVENT_HEAD_SHA="$HEAD" \
    bash -e "$ROOT/pending.sh" >"$ROOT/pend.out" 2>&1
prc=$?
if [ "$prc" -ne 0 ] \
  && [ "$(grep -c "^$HEAD pending$" "$ROOT/gh.log" || true)" -eq 1 ] \
  && grep -F -q 'UNVERIFIED: open-PR listing failed; re-evaluating (#482)' "$ROOT/desc.log" \
  && ! grep -F -q 'IN PROGRESS:' "$ROOT/desc.log"; then
  ok "#482: closed event, live PR 1 merged, listing failed → UNVERIFIED pending on \$HEAD, step nonzero"
else
  bad "#482: listing-fail UNVERIFIED: rc=$prc log=$(tr '\n' ' ' < "$ROOT/gh.log") desc=$(tr '\n' ' ' < "$ROOT/desc.log") summary=$(tr '\n' ' ' < "$ROOT/summary") out=$(tr '\n' ' ' < "$ROOT/pend.out")"
fi

echo
echo "pr-review-evidence.test.sh: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
