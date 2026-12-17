#!/usr/bin/env bash
set -uo pipefail

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
PREVIEW_URL_SCRIPT=${PREVIEW_URL_SCRIPT:-"$SCRIPT_DIR/../preview-url.sh"}
source "$SCRIPT_DIR/../lib/wall-timeout.sh"

ROOT=$(mktemp -d "${TMPDIR:-/tmp}/preview-url-test.XXXXXX") || exit 1
trap 'rm -rf "$ROOT"' EXIT
PASS=0
FAIL=0
ok() { printf '  ok   — %s\n' "$1"; PASS=$((PASS + 1)); }
bad() { printf '  FAIL — %s\n' "$1"; FAIL=$((FAIL + 1)); }
eq() {
  if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1 (expected '$3', got '$2')"; fi
}

export REAL_NODE REAL_JQ REAL_SLEEP REAL_DATE FIXTURE_SHA FIXTURE_DIR GH_LOG STUB_PIDS
REAL_NODE=$(command -v node)
REAL_JQ=$(command -v jq)
REAL_SLEEP=$(command -v sleep)
REAL_DATE=$(command -v date)
FIXTURE_SHA=0123456789abcdef0123456789abcdef01234567
BIN="$ROOT/bin"
mkdir -p "$BIN"
for tool in bash head cat awk mktemp rm; do
  ln -s "$(command -v "$tool")" "$BIN/$tool"
done

cat > "$BIN/gh" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
printf '%s\n' "$$" >> "$STUB_PIDS"
printf '%s\n' "$*" >> "$GH_LOG"
case "$1 $2" in
  'pr view')
    count=0
    if [[ -f "$FIXTURE_DIR/pr-view.count" ]]; then
      count=$(cat "$FIXTURE_DIR/pr-view.count")
    fi
    count=$((count + 1))
    printf '%s\n' "$count" > "$FIXTURE_DIR/pr-view.count"
    if [[ "$count" -ge "${HEAD_CHANGES_AT:-2}" && -n "${SECOND_HEAD_SHA:-}" ]]; then
      printf '%s\n' "$SECOND_HEAD_SHA"
    else
      printf '%s\n' "$FIXTURE_SHA"
    fi
    ;;
  'pr checks')
    if [[ "${7:-}" != name,state,link,description ]]; then
      echo 'Unknown JSON field requested from gh pr checks' >&2
      exit 1
    fi
    cat "$FIXTURE_DIR/checks.json"
    if [[ "$CHECKS_EXIT" != 0 ]]; then
      printf '%s\n' "${VERCEL_AUTOMATION_BYPASS_SECRET:-checks failed}" >&2
    fi
    exit "$CHECKS_EXIT"
    ;;
  'repo view') echo fixture/repo ;;
  "api repos/fixture/repo/deployments?sha=$FIXTURE_SHA&per_page="[0-9]*)
    # Like the API, return no more than the requested page.
    exec "$REAL_JQ" -c ".[:${2##*per_page=}]" "$FIXTURE_DIR/deployments.json"
    ;;
  api\ repos/fixture/repo/deployments/*/statuses)
    deployment_id=${2%/statuses}
    deployment_id=${deployment_id##*/}
    [[ "${3:-}" == --jq ]] || exit 92
    exec "$REAL_JQ" -r "$4" "$FIXTURE_DIR/$deployment_id.json"
    ;;
  'api repos/fixture/repo/actions/variables?per_page=1')
    [[ "${3:-} ${4:-}" == '--jq .total_count' ]] || exit 92
    if [[ "${GH_TOKEN:-}" == "${EXPECTED_VARIABLES_TOKEN:-unset}" ]]; then
      echo variables-token >> "$FIXTURE_DIR/list-token.log"
    else
      echo other-token >> "$FIXTURE_DIR/list-token.log"
    fi
    # A repository the token cannot see answers 404 here as well.
    if [[ -n "${VARIABLES_LIST_ERROR:-}" ]]; then
      echo 'gh: Not Found (HTTP 404)' >&2
      exit 1
    fi
    echo 0
    ;;
  api\ repos/fixture/repo/actions/variables/*)
    [[ "${3:-}" == --jq && "$4" == .value ]] || exit 92
    if [[ -n "${EXPECTED_VARIABLES_TOKEN:-}" && "${GH_TOKEN:-}" == "$EXPECTED_VARIABLES_TOKEN" ]]; then
      echo variables-token >> "$FIXTURE_DIR/token.log"
    else
      echo other-token >> "$FIXTURE_DIR/token.log"
    fi
    reads=0
    if [[ -f "$FIXTURE_DIR/variable-read.count" ]]; then
      reads=$(cat "$FIXTURE_DIR/variable-read.count")
    fi
    reads=$((reads + 1))
    printf '%s\n' "$reads" > "$FIXTURE_DIR/variable-read.count"
    if [[ -n "${VARIABLE_READ_ERROR:-}" ]]; then
      echo 'gh: Resource not accessible by integration (HTTP 403)' >&2
      exit 1
    fi
    var_name=${2##*/}
    if [[ -f "$FIXTURE_DIR/variables/$var_name" && "$reads" -ge "${VARIABLE_FROM_READ:-1}" ]]; then
      exec "$REAL_JQ" -r "$4" "$FIXTURE_DIR/variables/$var_name"
    fi
    echo 'gh: Not Found (HTTP 404)' >&2
    exit 1
    ;;
  *) echo "Unexpected gh call: $*" >&2; exit 93 ;;
esac
STUB

cat > "$BIN/node" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
printf '%s\n' "$$" >> "$STUB_PIDS"
output=$("$REAL_NODE" "$@")
result=$?
id_pattern='^[0-9]+([[:space:]][0-9]+)*$'
if [[ "$output" =~ $id_pattern ]]; then
  printf '%s\n' "$ID_TERMINATOR" >> "$FIXTURE_DIR/id-stream.log"
  printf '%s' "$output"
  [[ "$ID_TERMINATOR" != newline ]] || printf '\n'
elif [[ -n "$output" ]]; then
  printf '%s\n' "$output"
fi
exit "$result"
STUB

cat > "$ROOT/curl-stub" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
printf '%s\n' "$$" >> "$STUB_PIDS"
echo attempted >> "$FIXTURE_DIR/curl-attempts.log"
[[ "$#" == 12 && "$1 $2 $3 $4 $5" == "-q -s -o /dev/null -w" && "$6" == '%{http_code}\n%{redirect_url}' ]] || exit 94
[[ "$7 $8 $9" == "--max-redirs 0 --max-time" && "${10}" =~ ^[0-9]+$ && "${10}" -ge 1 && "${10}" -le 30 ]] || exit 94
[[ "${11}" == --globoff ]] || exit 94
request="${12}"
code="$HTTP_CODE"
status="$CURL_EXIT"
if [[ "$(cat "$FIXTURE_DIR/curl-attempts.log")" == attempted ]]; then
  code="${FIRST_HTTP_CODE:-$code}"
  status="${FIRST_CURL_EXIT:-$status}"
fi
location="${REDIRECT_LOCATION:-${REDIRECT_TO:-}}"
if [[ -n "${REDIRECT_TO:-}" && "$request" == "$REDIRECT_TO" ]]; then
  code="$REDIRECT_CODE"
  location=""
elif [[ "$request" != "$EXPECTED_PROBE_URL" ]]; then
  exit 94
fi
echo 'curl verified URL with no automatic redirects' >> "$FIXTURE_DIR/curl.log"
if [[ "$status" != 0 ]]; then printf '%s\n' "$EXPECTED_PROBE_URL" >&2; fi
printf '%s\n%s' "$code" "$location"
exit "$status"
STUB

# With FAKE_CLOCK set, `date +%s` reads that file and `sleep N` advances it
# by N, so a case can poll several times without waiting in real time.
cat > "$BIN/sleep" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$$" >> "$STUB_PIDS"
if [[ -n "${FAKE_CLOCK:-}" ]]; then
  now=$(<"$FAKE_CLOCK")
  printf '%s\n' "$((now + ${1%s}))" > "$FAKE_CLOCK"
  printf '%s\n' "$1" >> "$FIXTURE_DIR/sleep.log"
  exit 0
fi
exec "$REAL_SLEEP" "$@"
STUB

cat > "$BIN/date" <<'STUB'
#!/usr/bin/env bash
if [[ -n "${FAKE_CLOCK:-}" && "$*" == +%s ]]; then
  printf '%s\n' "$(<"$FAKE_CLOCK")"
  exit 0
fi
exec "$REAL_DATE" "$@"
STUB
chmod +x "$BIN/gh" "$BIN/node" "$BIN/sleep" "$BIN/date" "$ROOT/curl-stub"

DEPLOY_URL=https://first-preview.vercel.app
CHECK_URL=https://check-preview.vercel.app
LAST_URL=https://last-preview.vercel.app
STATUS_QUERY='.[0] | [(.state // ""), (if (.creator.login == "vercel[bot]" and .creator.type == "Bot") then "true" else "false" end), ((.environment_url | select(type == "string" and length > 0)) // .target_url // ""), (.environment // "")] | join("\u001f")'
CHECK_CALLS=$'pr view 376 -R fixture/repo --json headRefOid -q .headRefOid\npr checks 376 -R fixture/repo --json name,state,link,description'
DEPLOY_CALLS="$CHECK_CALLS"$'\nrepo view -R fixture/repo --json nameWithOwner -q .nameWithOwner'
DEPLOY_CALLS="$DEPLOY_CALLS"$'\n'"api repos/fixture/repo/deployments?sha=$FIXTURE_SHA&per_page=100"
FIRST_CALLS="$DEPLOY_CALLS"$'\n'"api repos/fixture/repo/deployments/101/statuses --jq $STATUS_QUERY"

# Active verification reads deployments directly, without the checks fast path.
WITHOUT_CHECKS_EMPTY=$(printf '%s\n' "$DEPLOY_CALLS" | sed '/^pr checks /d')

VERIFIED_QUERY="$STATUS_QUERY"
FIRST_VERIFIED="$WITHOUT_CHECKS_EMPTY"$'\n'"api repos/fixture/repo/deployments/101/statuses --jq $VERIFIED_QUERY"
BOTH_VERIFIED="$FIRST_VERIFIED"$'\n'"api repos/fixture/repo/deployments/102/statuses --jq $VERIFIED_QUERY"

reset_case() {
  FIXTURE_DIR="$ROOT/$1"
  mkdir -p "$FIXTURE_DIR"
  GH_LOG="$FIXTURE_DIR/gh.log"
  STUB_PIDS="$FIXTURE_DIR/pids.log"
  : > "$GH_LOG"
  : > "$STUB_PIDS"
  : > "$FIXTURE_DIR/curl.log"
  : > "$FIXTURE_DIR/curl-attempts.log"
  : > "$FIXTURE_DIR/id-stream.log"
  printf '%s\n' '[]' > "$FIXTURE_DIR/checks.json"
  printf '%s\n' '[{"id":101},{"id":102}]' > "$FIXTURE_DIR/deployments.json"
  printf '[{"state":"success","environment_url":"%s"}]\n' "$DEPLOY_URL" > "$FIXTURE_DIR/101.json"
  printf '[{"state":"success","environment_url":"%s"}]\n' "$LAST_URL" > "$FIXTURE_DIR/102.json"
  export CHECKS_EXIT=0 ID_TERMINATOR=none CURL_EXIT=0 HTTP_CODE=200
  export REDIRECT_TO="" REDIRECT_LOCATION="" REDIRECT_CODE=200
  export EXPECTED_PROBE_URL="$DEPLOY_URL"
  unset CI HANG_INSPECT SECOND_HEAD_SHA HEAD_CHANGES_AT FAKE_CLOCK
  unset GIBSON_PREVIEW_VARIABLES_TOKEN EXPECTED_VARIABLES_TOKEN VARIABLE_READ_ERROR VARIABLE_FROM_READ
  unset VARIABLES_LIST_ERROR FIRST_HTTP_CODE FIRST_CURL_EXIT MID_RECHECKS
  CASE_TMPDIR="$FIXTURE_DIR/tmp"
  mkdir -p "$CASE_TMPDIR"
  BYPASS_SECRET=""
  export GIBSON_EXPECTED_PREVIEW_SHA="$FIXTURE_SHA"
  export VERCEL_TRUSTED_PREVIEW_ORIGIN="$DEPLOY_URL"
  CASE_TIMEOUT=2
  ln -sf "$ROOT/curl-stub" "$BIN/curl"
}

run_case() {
  local name="$1" expected_exit="$2" expected_url="$3" expected_calls="$4" expected_error="$5"
  shift 5
  local result started="$SECONDS" child alive=0
  run_with_wall_timeout 10 env PATH="$BIN" TMPDIR="$CASE_TMPDIR" VERCEL_AUTOMATION_BYPASS_SECRET="$BYPASS_SECRET" \
    bash "$PREVIEW_URL_SCRIPT" 376 --repo fixture/repo --timeout "$CASE_TIMEOUT" "$@" \
    > "$FIXTURE_DIR/stdout" 2> "$FIXTURE_DIR/stderr"
  result=$?
  eq "$name: exit" "$result" "$expected_exit"
  eq "$name: no scratch files remain" "$(ls -A "$CASE_TMPDIR" 2>/dev/null)" ''
  if [[ -n "$expected_url" ]]; then
    printf '%s\n' "$expected_url" > "$FIXTURE_DIR/expected-stdout"
  else
    : > "$FIXTURE_DIR/expected-stdout"
  fi
  if cmp -s "$FIXTURE_DIR/stdout" "$FIXTURE_DIR/expected-stdout"; then
    ok "$name: chosen URL / empty failure stdout"
  else
    bad "$name: chosen URL / empty failure stdout"
  fi
  raw_calls=$(cat "$GH_LOG")
  recheck_line='pr view 376 -R fixture/repo --json headRefOid -q .headRefOid'
  compared="$raw_calls"
  # A chosen URL is re-checked against the trusted head before each probe
  # request and before it is printed. Call lists name the lookup; the
  # trailing views are those checks, and their number is asserted below.
  local rest rechecks=0 expected_rechecks
  if [[ "$raw_calls" == "$expected_calls"* ]]; then
    rest=${raw_calls#"$expected_calls"}
    while [[ "$rest" == $'\n'"$recheck_line"* ]]; do
      rest=${rest#$'\n'"$recheck_line"}
      rechecks=$((rechecks + 1))
    done
    [[ -n "$rest" ]] || compared="$expected_calls"
  fi
  # A probe that is retried re-checks the head before the next lookup pass;
  # the case lists those views in expected_calls and counts them here.
  rechecks=$((rechecks + ${MID_RECHECKS:-0}))
  eq "$name: exact gh calls" "$compared" "$expected_calls"
  if [[ "$compared" == "$expected_calls" ]]; then
    expected_rechecks=0
    if [[ -n "${GIBSON_EXPECTED_PREVIEW_SHA:-}" ]]; then
      expected_rechecks=$(wc -l < "$FIXTURE_DIR/curl-attempts.log" | tr -d ' ')
      [[ "$expected_exit" != 0 ]] || expected_rechecks=$((expected_rechecks + 1))
    fi
    eq "$name: head re-checked before each request and the output" "$rechecks" "$expected_rechecks"
  fi
  if [[ "$expected_exit" == 0 && -n "${GIBSON_EXPECTED_PREVIEW_SHA:-}" ]]; then
    case "$raw_calls" in
      *"$recheck_line") ok "$name: rechecked head before printing" ;;
      *) bad "$name: rechecked head before printing" ;;
    esac
  fi
  if [[ -n "$expected_error" ]]; then
    if grep -Fq -- "$expected_error" "$FIXTURE_DIR/stderr"; then ok "$name: error"; else bad "$name: error"; fi
  elif [[ ! -s "$FIXTURE_DIR/stderr" ]]; then
    ok "$name: empty stderr"
  else
    bad "$name: empty stderr"
  fi
  while IFS= read -r child; do
    if kill -0 "$child" 2>/dev/null; then
      alive=$((alive + 1))
      kill -TERM "$child" 2>/dev/null || true
    fi
  done < "$STUB_PIDS"
  eq "$name: no stub child remains" "$alive" 0
  if [[ "$CASE_TIMEOUT" == 20 ]]; then
    if [[ $((SECONDS - started)) -lt 10 ]]; then ok "$name: before timeout"; else bad "$name: before timeout"; fi
  fi
  if [[ -n "$BYPASS_SECRET" ]]; then
    if grep -Fq "$BYPASS_SECRET" "$FIXTURE_DIR/stderr" "$GH_LOG" "$FIXTURE_DIR/curl.log" "$FIXTURE_DIR/id-stream.log" "$STUB_PIDS"; then
      bad "$name: bypass secret redacted"
    else
      ok "$name: bypass secret redacted"
    fi
  fi
}

reset_case stale-event-head
GIBSON_EXPECTED_PREVIEW_SHA=1111111111111111111111111111111111111111
BYPASS_SECRET=offline-canary
run_case 'stale CI event refuses deployment lookup' 1 '' 'pr view 376 -R fixture/repo --json headRefOid -q .headRefOid' 'PR head changed' --bypass --probe
eq 'stale CI run sends no HTTP request' "$(cat "$FIXTURE_DIR/curl-attempts.log")" ''

reset_case single
echo '[{"id":101}]' > "$FIXTURE_DIR/deployments.json"
CASE_TIMEOUT=20
run_case 'AC1 one deployment' 0 "$DEPLOY_URL" "$FIRST_CALLS" ''

for terminator in newline none; do
  reset_case "last-$terminator"
  ID_TERMINATOR="$terminator"
  echo '[{"id":103},{"id":101},{"id":102}]' > "$FIXTURE_DIR/deployments.json"
  echo '[{"state":"pending","environment_url":"https://pending.vercel.app"},{"state":"failure","target_url":"https://failed.vercel.app"}]' > "$FIXTURE_DIR/103.json"
  printf '[{"state":"success","environment_url":null,"target_url":null},{"state":"success","environment_url":"%s"}]\n' "$DEPLOY_URL" > "$FIXTURE_DIR/101.json"
  printf '[{"state":"success","environment_url":null,"target_url":"%s"}]\n' "$LAST_URL" > "$FIXTURE_DIR/102.json"
  calls="$DEPLOY_CALLS"
  for deployment_id in 103 101 102; do
    calls="$calls"$'\n'"api repos/fixture/repo/deployments/$deployment_id/statuses --jq $STATUS_QUERY"
  done
  run_case "AC1 last deployment ($terminator)" 0 "$LAST_URL" "$calls" ''
  eq "AC1 ID stream actually forced ($terminator)" "$(head -n1 "$FIXTURE_DIR/id-stream.log")" "$terminator"
done

reset_case first
run_case 'AC1 first qualifying URL wins' 0 "$DEPLOY_URL" "$FIRST_CALLS" ''

reset_case stale-success
echo '[{"id":101}]' > "$FIXTURE_DIR/deployments.json"
printf '[{"state":"pending","environment_url":"https://pending.vercel.app"},{"state":"success","environment_url":"%s"},{"state":"success","environment_url":"https://older.vercel.app"}]\n' "$DEPLOY_URL" > "$FIXTURE_DIR/101.json"
run_case 'AC1 older success behind a newer pending status is not a preview' 1 '' "$FIRST_CALLS" 'no preview URL'

reset_case latest-success
printf '[{"state":"success","environment_url":"%s"},{"state":"failure","environment_url":"https://failed.vercel.app"},{"state":"success","environment_url":"https://older.vercel.app"}]\n' "$DEPLOY_URL" > "$FIXTURE_DIR/101.json"
run_case 'AC1 latest success wins' 0 "$DEPLOY_URL" "$FIRST_CALLS" ''

reset_case checks-success
printf '[{"name":"Preview deployment","state":"SUCCESS","link":"%s","targetUrl":"https://wrong.vercel.app"}]\n' "$CHECK_URL" > "$FIXTURE_DIR/checks.json"
run_case 'AC2 checks success' 0 "$CHECK_URL" "$CHECK_CALLS" ''

reset_case checks-fallback-link
printf '[{"name":"Other check","state":"SUCCESS","link":"%s"}]\n' "$CHECK_URL" > "$FIXTURE_DIR/checks.json"
run_case 'AC2 secondary link filter' 0 "$CHECK_URL" "$CHECK_CALLS" ''

for check_state in FAILURE PENDING SKIPPED missing; do
  reset_case "checks-state-$check_state"
  if [[ "$check_state" == missing ]]; then
    printf '[{"name":"Preview deployment","link":"%s"}]\n' "$CHECK_URL" > "$FIXTURE_DIR/checks.json"
  else
    printf '[{"name":"Preview deployment","state":"%s","link":"%s"}]\n' "$check_state" "$CHECK_URL" > "$FIXTURE_DIR/checks.json"
  fi
  run_case "AC2 check state $check_state is not a preview" 0 "$DEPLOY_URL" "$FIRST_CALLS" ''
done

reset_case checks-success-after-failure
printf '[{"name":"Preview deployment","state":"FAILURE","link":"https://failed.vercel.app"},{"name":"Other check","state":"SUCCESS","link":"%s"}]\n' "$CHECK_URL" > "$FIXTURE_DIR/checks.json"
run_case 'AC2 failed check is skipped for a successful one' 0 "$CHECK_URL" "$CHECK_CALLS" ''

for link in https://vercel.com/team/project/deployment https://example.com/x.vercel.app http://check-preview.vercel.app https://check-preview.vercel.app.example.com 'not a url'; do
  reset_case "checks-link-${link//[^a-z.]/_}"
  printf '[{"name":"Preview deployment","state":"SUCCESS","link":"%s"}]\n' "$link" > "$FIXTURE_DIR/checks.json"
  run_case "AC2 details link $link is not a preview URL" 0 "$DEPLOY_URL" "$FIRST_CALLS" ''
done

reset_case checks-failure
CHECKS_EXIT=1
printf '[{"name":"Preview","state":"SUCCESS","link":"%s"}]\n' "$CHECK_URL" > "$FIXTURE_DIR/checks.json"
run_case 'AC2 nonzero checks still uses a successful preview link' 0 "$CHECK_URL" "$CHECK_CALLS" ''

reset_case checks-invalid
echo '{not JSON' > "$FIXTURE_DIR/checks.json"
run_case 'AC2 invalid JSON falls through' 0 "$DEPLOY_URL" "$FIRST_CALLS" ''

for link_kind in missing null; do
  reset_case "checks-$link_kind"
  if [[ "$link_kind" == missing ]]; then
    echo '[{"name":"Preview deployment","targetUrl":"https://wrong.vercel.app","url":"https://wrong.vercel.app"}]' > "$FIXTURE_DIR/checks.json"
  else
    echo '[{"name":"Preview deployment","link":null,"targetUrl":"https://wrong.vercel.app"}]' > "$FIXTURE_DIR/checks.json"
  fi
  run_case "AC2 $link_kind link" 0 "$DEPLOY_URL" "$FIRST_CALLS" ''
done

for curl_exit in 7 6 28; do
  for code in 000 200 403 '' invalid; do
    reset_case "probe-$curl_exit-${code:-empty}"
    CURL_EXIT="$curl_exit"
    HTTP_CODE="$code"
    run_case "AC3 curl exit $curl_exit output ${code:-empty}" 1 '' "$FIRST_VERIFIED" 'did not respond' --probe
    eq 'AC3 curl invocation' "$(cat "$FIXTURE_DIR/curl.log")" 'curl verified URL with no automatic redirects'
  done
done

for code in 000 '' invalid 000000 199 400 404 429 500 600 2000 '200 extra'; do
  reset_case "code-${code:-empty}"
  HTTP_CODE="$code"
  run_case "AC3 rejected HTTP ${code:-empty}" 1 '' "$FIRST_VERIFIED" 'did not respond' --probe
done

for code in 200 204 299; do
  reset_case "code-$code"
  HTTP_CODE="$code"
  run_case "AC3 accepted HTTP $code" 0 "$DEPLOY_URL" "$FIRST_VERIFIED" '' --probe
  eq 'AC3 curl invocation' "$(cat "$FIXTURE_DIR/curl.log")" 'curl verified URL with no automatic redirects'
done

for final_code in 200 403; do
  reset_case "redirect-$final_code"
  HTTP_CODE=301
  REDIRECT_TO="$DEPLOY_URL/ready"
  REDIRECT_CODE="$final_code"
  if [[ "$final_code" == 200 ]]; then
    run_case 'follow verified public redirect to 200, print the deployment URL' 0 "$DEPLOY_URL" "$FIRST_VERIFIED" '' --probe
    eq 'redirect destination was probed' "$(wc -l < "$FIXTURE_DIR/curl-attempts.log" | tr -d ' ')" 2
  else
    run_case 'public redirect ending at a login wall fails' 1 '' "$FIRST_VERIFIED" 'Vercel Deployment Protection' --probe
  fi
done
reset_case public-bracketed-redirect
HTTP_CODE=302
REDIRECT_TO="$DEPLOY_URL/search?filter[state]=active"
run_case 'follow same-origin redirect with a literal bracketed query' 0 "$DEPLOY_URL" "$FIRST_VERIFIED" '' --probe

reset_case public-cross-origin-redirect
HTTP_CODE=302
REDIRECT_TO="$LAST_URL/ready"
run_case 'public redirect cannot leave verified origin' 1 '' "$FIRST_VERIFIED" 'outside its verified origin' --probe
eq 'no cross-origin follow-up' "$(wc -l < "$FIXTURE_DIR/curl-attempts.log" | tr -d ' ')" '1'

reset_case redirect-without-location
HTTP_CODE=399
run_case 'public redirect without a destination fails' 1 '' "$FIRST_VERIFIED" 'no usable destination' --probe

reset_case no-curl
rm "$BIN/curl"
run_case 'AC3 curl missing' 1 '' "$FIRST_VERIFIED" 'curl' --probe
eq 'AC3 no curl invoked' "$(cat "$FIXTURE_DIR/curl.log")" ''

reset_case no-preview
echo '[]' > "$FIXTURE_DIR/deployments.json"
run_case 'AC4 own no-preview timeout (not watchdog 124)' 1 '' "$DEPLOY_CALLS" 'no preview URL'

reset_case no-success
echo '[{"id":101}]' > "$FIXTURE_DIR/deployments.json"
echo '[{"state":"failure","environment_url":"https://failed.vercel.app"},{"state":"pending","target_url":"https://pending.vercel.app"}]' > "$FIXTURE_DIR/101.json"
run_case 'AC5 no success is not a preview' 1 '' "$FIRST_CALLS" 'no preview URL'

reset_case bypass-missing
run_case 'AC5 bypass requires secret' 1 '' '' '--bypass needs VERCEL_AUTOMATION_BYPASS_SECRET' --bypass

for code in 401 403; do
  reset_case "protected-$code"
  HTTP_CODE="$code"
  run_case "AC5 protected HTTP $code" 1 '' "$FIRST_VERIFIED" 'Vercel Deployment Protection' --probe
  if grep -Fq 'a missing result, not a pass' "$FIXTURE_DIR/stderr"; then
    ok "AC5 protected HTTP $code remains missing, not pass"
  else
    bad "AC5 protected HTTP $code remains missing, not pass"
  fi
done

for scenario in success checks-failure curl-failure protected invalid no-curl no-preview; do
  reset_case "canary-$scenario"
  BYPASS_SECRET="preview-canary-${ROOT##*/}-$scenario"
  EXPECTED_PROBE_URL="$DEPLOY_URL?x-vercel-protection-bypass=$BYPASS_SECRET"
  expected_url="$EXPECTED_PROBE_URL&x-vercel-set-bypass-cookie=true"
  expected_exit=0
  expected_error=''
  expected_calls="$FIRST_VERIFIED"
  case "$scenario" in
    checks-failure) CHECKS_EXIT=1 ;;
    curl-failure) CURL_EXIT=7; HTTP_CODE=000; expected_exit=1; expected_url=''; expected_error='did not respond' ;;
    protected) HTTP_CODE=403; expected_exit=1; expected_url=''; expected_error='a missing result, not a pass' ;;
    invalid) HTTP_CODE=invalid; expected_exit=1; expected_url=''; expected_error='did not respond' ;;
    no-curl) rm "$BIN/curl"; expected_exit=1; expected_url=''; expected_error='curl' ;;
    no-preview)
      echo '[]' > "$FIXTURE_DIR/deployments.json"
      expected_exit=1; expected_url=''; expected_error='no preview URL'; expected_calls="$WITHOUT_CHECKS_EMPTY"
      ;;
  esac
  run_case "AC5 bypass canary $scenario" "$expected_exit" "$expected_url" "$expected_calls" "$expected_error" --bypass --probe
done

for origin in '' 'http://first-preview.vercel.app' 'https://*.vercel.app' "$DEPLOY_URL/path" "$DEPLOY_URL?query" 'https://account@first-preview.vercel.app'; do
  reset_case "origin-config-$RANDOM"
  VERCEL_TRUSTED_PREVIEW_ORIGIN="$origin"
  BYPASS_SECRET=offline-canary
  run_case 'invalid trusted origin' 1 '' '' 'exact HTTPS VERCEL_TRUSTED_PREVIEW_ORIGIN' --bypass --probe
  eq 'invalid configuration makes no HTTP request' "$(cat "$FIXTURE_DIR/curl-attempts.log")" ''
done

for candidate in "$LAST_URL" "http://first-preview.vercel.app" "$DEPLOY_URL:8443" "https://user@first-preview.vercel.app" "$DEPLOY_URL#fragment"; do
  reset_case "origin-mismatch-$RANDOM"
  printf '[{"state":"success","environment_url":"%s"}]\n' "$candidate" > "$FIXTURE_DIR/101.json"
  BYPASS_SECRET=offline-canary
  run_case 'unauthorized preview is rejected' 1 '' "$BOTH_VERIFIED" 'matching VERCEL_TRUSTED_PREVIEW_ORIGIN' --bypass --probe
  eq 'mismatched candidate makes no HTTP request' "$(cat "$FIXTURE_DIR/curl-attempts.log")" ''
done

for state in pending failure; do
  reset_case "newest-status-$state"
  printf '[{"name":"Preview deployment","state":"SUCCESS","link":"%s"}]\n' "$DEPLOY_URL" > "$FIXTURE_DIR/checks.json"
  echo '[{"id":101}]' > "$FIXTURE_DIR/deployments.json"
  printf '[{"state":"%s","environment_url":"%s"},{"state":"success","environment_url":"%s"}]\n' "$state" "$DEPLOY_URL" "$DEPLOY_URL" > "$FIXTURE_DIR/101.json"
  BYPASS_SECRET=offline-canary
  run_case 'green check cannot override current deployment status' 1 '' "$FIRST_VERIFIED" 'no preview URL' --bypass --probe
  eq 'stale deployment makes no HTTP request' "$(cat "$FIXTURE_DIR/curl-attempts.log")" ''
done

reset_case public-provider
unset VERCEL_TRUSTED_PREVIEW_ORIGIN
printf '[{"state":"success","creator":{"login":"vercel[bot]","type":"Bot"},"environment_url":"","target_url":"%s"}]\n' "$DEPLOY_URL" > "$FIXTURE_DIR/101.json"
run_case 'public provider status can supply its fallback target' 0 "$DEPLOY_URL" "$FIRST_VERIFIED" '' --probe

reset_case public-other-publisher
unset VERCEL_TRUSTED_PREVIEW_ORIGIN
run_case 'public probe rejects unverifiable publishers' 1 '' "$BOTH_VERIFIED" 'no preview URL' --probe
eq 'unverified publisher receives no HTTP request' "$(cat "$FIXTURE_DIR/curl-attempts.log")" ''

reset_case public-other-host
unset VERCEL_TRUSTED_PREVIEW_ORIGIN
printf '%s\n' '[{"state":"success","creator":{"login":"vercel[bot]","type":"Bot"},"environment_url":"https://example.test/"}]' > "$FIXTURE_DIR/101.json"
run_case 'provider default excludes other hosts' 1 '' "$BOTH_VERIFIED" 'no preview URL' --probe
eq 'unconfigured host receives no HTTP request' "$(cat "$FIXTURE_DIR/curl-attempts.log")" ''

VERCEL_BOT='"creator":{"login":"vercel[bot]","type":"Bot"}'
for newer in failure error no-url; do
  reset_case "public-newer-$newer"
  unset VERCEL_TRUSTED_PREVIEW_ORIGIN
  if [[ "$newer" == no-url ]]; then
    printf '[{"state":"success",%s,"environment_url":"","target_url":""}]\n' "$VERCEL_BOT" > "$FIXTURE_DIR/101.json"
  else
    printf '[{"state":"%s",%s,"environment_url":"https://other-preview.vercel.app"}]\n' "$newer" "$VERCEL_BOT" > "$FIXTURE_DIR/101.json"
  fi
  printf '[{"state":"success",%s,"environment_url":"%s"}]\n' "$VERCEL_BOT" "$LAST_URL" > "$FIXTURE_DIR/102.json"
  EXPECTED_PROBE_URL="$LAST_URL"
  run_case "public probe scans past a newer finished $newer record" 0 "$LAST_URL" "$BOTH_VERIFIED" '' --probe
done

reset_case public-newer-pending
unset VERCEL_TRUSTED_PREVIEW_ORIGIN
printf '[{"state":"pending",%s,"target_url":"https://vercel.com/team/app/1"}]\n' "$VERCEL_BOT" > "$FIXTURE_DIR/101.json"
printf '[{"state":"success",%s,"environment_url":"%s"}]\n' "$VERCEL_BOT" "$LAST_URL" > "$FIXTURE_DIR/102.json"
run_case 'public probe waits for a newer in-progress Vercel deployment' 1 '' "$FIRST_VERIFIED" 'no preview URL' --probe
eq 'in-progress public replacement makes no HTTP request' "$(cat "$FIXTURE_DIR/curl-attempts.log")" ''

reset_case public-no-statuses
unset VERCEL_TRUSTED_PREVIEW_ORIGIN
printf '%s\n' '[]' > "$FIXTURE_DIR/101.json"
printf '[{"state":"success",%s,"environment_url":"%s"}]\n' "$VERCEL_BOT" "$LAST_URL" > "$FIXTURE_DIR/102.json"
run_case 'public probe waits for a newer deployment with no statuses' 1 '' "$FIRST_VERIFIED" 'no preview URL' --probe
eq 'status-less public replacement makes no HTTP request' "$(cat "$FIXTURE_DIR/curl-attempts.log")" ''

reset_case unidentified-deployment
printf '%s\n' '[{"state":"pending","environment":"Preview","environment_url":"","target_url":""}]' > "$FIXTURE_DIR/101.json"
printf '[{"state":"success","environment":"Preview","environment_url":"%s"}]\n' "$DEPLOY_URL" > "$FIXTURE_DIR/102.json"
BYPASS_SECRET=offline-canary
run_case 'unidentified newer deployment in the trusted environment blocks fallback' 1 '' "$BOTH_VERIFIED" 'no preview URL' --bypass
eq 'unidentified replacement receives no HTTP request' "$(cat "$FIXTURE_DIR/curl-attempts.log")" ''

reset_case pending-dashboard
printf '%s\n' '[{"state":"pending","environment":"Preview","target_url":"https://dashboard.example.test/project"}]' > "$FIXTURE_DIR/101.json"
printf '[{"state":"success","environment":"Preview","environment_url":"%s"}]\n' "$DEPLOY_URL" > "$FIXTURE_DIR/102.json"
BYPASS_SECRET=offline-canary
run_case 'dashboard-only pending deployment blocks older success in the same environment' 1 '' "$BOTH_VERIFIED" 'no preview URL' --bypass --probe
eq 'dashboard-only replacement makes no HTTP request' "$(cat "$FIXTURE_DIR/curl-attempts.log")" ''

reset_case sibling-failure
printf '%s\n' '[{"state":"failure","environment":"Other","environment_url":"https://other-preview.vercel.app"}]' > "$FIXTURE_DIR/101.json"
printf '[{"state":"success","environment":"Preview","environment_url":"%s"}]\n' "$DEPLOY_URL" > "$FIXTURE_DIR/102.json"
BYPASS_SECRET=offline-canary
EXPECTED_PROBE_URL="$DEPLOY_URL?x-vercel-protection-bypass=offline-canary"
run_case 'failed sibling deployment does not block the trusted origin' 0 "$EXPECTED_PROBE_URL&x-vercel-set-bypass-cookie=true" "$BOTH_VERIFIED" '' --bypass --probe

reset_case no-statuses-yet
printf '%s\n' '[]' > "$FIXTURE_DIR/101.json"
printf '[{"state":"success","environment":"Preview","environment_url":"%s"}]\n' "$DEPLOY_URL" > "$FIXTURE_DIR/102.json"
BYPASS_SECRET=offline-canary
run_case 'newer deployment with no statuses blocks an older trusted success' 1 '' "$BOTH_VERIFIED" 'no preview URL' --bypass --probe
eq 'status-less replacement makes no HTTP request' "$(cat "$FIXTURE_DIR/curl-attempts.log")" ''

reset_case pending-no-environment
printf '%s\n' '[{"state":"pending","environment_url":"https://other-preview.vercel.app"}]' > "$FIXTURE_DIR/101.json"
printf '[{"state":"success","environment":"Preview","environment_url":"%s"}]\n' "$DEPLOY_URL" > "$FIXTURE_DIR/102.json"
BYPASS_SECRET=offline-canary
run_case 'in-progress deployment with no environment blocks an older trusted success' 1 '' "$BOTH_VERIFIED" 'no preview URL' --bypass --probe
eq 'environment-less replacement makes no HTTP request' "$(cat "$FIXTURE_DIR/curl-attempts.log")" ''

reset_case trusted-no-environment
printf '%s\n' '[{"state":"in_progress","environment":"Other","target_url":"https://vercel.com/team/other/1"}]' > "$FIXTURE_DIR/101.json"
printf '[{"state":"success","environment_url":"%s"}]\n' "$DEPLOY_URL" > "$FIXTURE_DIR/102.json"
BYPASS_SECRET=offline-canary
run_case 'trusted success naming no environment waits for any in-progress deployment' 1 '' "$BOTH_VERIFIED" 'no preview URL' --bypass --probe

for sibling_state in failure error success inactive; do
  reset_case "shared-environment-$sibling_state"
  printf '[{"state":"%s","environment":"Preview","environment_url":"https://other-preview.vercel.app"}]\n' "$sibling_state" > "$FIXTURE_DIR/101.json"
  printf '[{"state":"success","environment":"Preview","environment_url":"%s"}]\n' "$DEPLOY_URL" > "$FIXTURE_DIR/102.json"
  BYPASS_SECRET=offline-canary
  EXPECTED_PROBE_URL="$DEPLOY_URL?x-vercel-protection-bypass=offline-canary"
  run_case "finished $sibling_state of another project in a shared environment does not block" 0 "$EXPECTED_PROBE_URL&x-vercel-set-bypass-cookie=true" "$BOTH_VERIFIED" '' --bypass --probe
done

reset_case pending-other-environment
printf '%s\n' '[{"state":"pending","environment":"Preview – other","target_url":"https://vercel.com/team/other/1"}]' > "$FIXTURE_DIR/101.json"
printf '[{"state":"success","environment":"Preview – app","environment_url":"%s"}]\n' "$DEPLOY_URL" > "$FIXTURE_DIR/102.json"
BYPASS_SECRET=offline-canary
EXPECTED_PROBE_URL="$DEPLOY_URL?x-vercel-protection-bypass=offline-canary"
run_case 'in-progress deployment in a different environment does not block' 0 "$EXPECTED_PROBE_URL&x-vercel-set-bypass-cookie=true" "$BOTH_VERIFIED" '' --bypass --probe

reset_case multiple-projects
printf '[{"state":"success","environment_url":"","target_url":"%s"}]\n' "$DEPLOY_URL" > "$FIXTURE_DIR/101.json"
printf '[{"state":"success","environment_url":"","target_url":"%s"}]\n' "$LAST_URL" > "$FIXTURE_DIR/102.json"
VERCEL_TRUSTED_PREVIEW_ORIGIN="$LAST_URL"
BYPASS_SECRET=offline-canary
EXPECTED_PROBE_URL="$LAST_URL?x-vercel-protection-bypass=offline-canary"
run_case 'skip an unrelated deployment before the trusted origin' 0 "$EXPECTED_PROBE_URL&x-vercel-set-bypass-cookie=true" "$BOTH_VERIFIED" '' --bypass --probe

reset_case eleventh-deployment
page_calls="$WITHOUT_CHECKS_EMPTY"
ids=''
for deployment_id in 201 202 203 204 205 206 207 208 209 210; do
  ids="$ids{\"id\":$deployment_id},"
  printf '%s\n' '[{"state":"failure","environment":"Other","environment_url":"https://other-preview.vercel.app"}]' > "$FIXTURE_DIR/$deployment_id.json"
  page_calls="$page_calls"$'\n'"api repos/fixture/repo/deployments/$deployment_id/statuses --jq $VERIFIED_QUERY"
done
printf '[%s{"id":101}]\n' "$ids" > "$FIXTURE_DIR/deployments.json"
page_calls="$page_calls"$'\n'"api repos/fixture/repo/deployments/101/statuses --jq $VERIFIED_QUERY"
BYPASS_SECRET=offline-canary
EXPECTED_PROBE_URL="$DEPLOY_URL?x-vercel-protection-bypass=offline-canary"
run_case 'trusted deployment is found as the eleventh record for the head' 0 "$EXPECTED_PROBE_URL&x-vercel-set-bypass-cookie=true" "$page_calls" '' --bypass --probe

reset_case older-deployment
printf '[{"state":"pending","environment_url":"%s"}]\n' "$DEPLOY_URL" > "$FIXTURE_DIR/101.json"
printf '[{"state":"success","environment_url":"%s"}]\n' "$DEPLOY_URL" > "$FIXTURE_DIR/102.json"
BYPASS_SECRET=offline-canary
run_case 'older deployment cannot supply a credential-bearing URL' 1 '' "$FIRST_VERIFIED" 'no preview URL' --bypass
eq 'older deployment makes no HTTP request' "$(cat "$FIXTURE_DIR/curl-attempts.log")" ''

reset_case protected-redirect
BYPASS_SECRET=offline-canary
EXPECTED_PROBE_URL="$DEPLOY_URL?x-vercel-protection-bypass=$BYPASS_SECRET"
HTTP_CODE=307
REDIRECT_LOCATION="$DEPLOY_URL/en"
REDIRECT_TO="$DEPLOY_URL/en?x-vercel-protection-bypass=$BYPASS_SECRET"
run_case 'protected probe follows a same-origin redirect and prints the deployment URL' 0 "$EXPECTED_PROBE_URL&x-vercel-set-bypass-cookie=true" "$FIRST_VERIFIED" '' --bypass --probe
eq 'protected curl does not follow redirects itself' "$(cat "$FIXTURE_DIR/curl.log")" $'curl verified URL with no automatic redirects\ncurl verified URL with no automatic redirects'

reset_case protected-relative-redirect
BYPASS_SECRET=offline-canary
EXPECTED_PROBE_URL="$DEPLOY_URL?x-vercel-protection-bypass=$BYPASS_SECRET"
HTTP_CODE=308
REDIRECT_LOCATION='/en'
REDIRECT_TO="$DEPLOY_URL/en?x-vercel-protection-bypass=$BYPASS_SECRET"
run_case 'protected probe resolves a relative redirect on the trusted origin' 0 "$EXPECTED_PROBE_URL&x-vercel-set-bypass-cookie=true" "$FIRST_VERIFIED" '' --bypass --probe

reset_case protected-cross-origin
BYPASS_SECRET=offline-canary
EXPECTED_PROBE_URL="$DEPLOY_URL?x-vercel-protection-bypass=$BYPASS_SECRET"
HTTP_CODE=302
REDIRECT_LOCATION="$LAST_URL/away"
run_case 'protected redirect cannot leave the verified origin' 1 '' "$FIRST_VERIFIED" 'outside its verified origin' --bypass --probe
eq 'no protected cross-origin follow-up' "$(wc -l < "$FIXTURE_DIR/curl-attempts.log" | tr -d ' ')" '1'

reset_case trusted-with-query
BYPASS_SECRET='offline&canary'
printf '[{"state":"success","environment_url":"%s/app?lang=en"}]\n' "$DEPLOY_URL" > "$FIXTURE_DIR/101.json"
EXPECTED_PROBE_URL="$DEPLOY_URL/app?lang=en&x-vercel-protection-bypass=offline%26canary"
run_case 'trusted URL preserves path and encodes credential' 0 "$EXPECTED_PROBE_URL&x-vercel-set-bypass-cookie=true" "$FIRST_VERIFIED" '' --bypass --probe
# The printed URL carries the encoded credential, which the raw-secret mask
# does not match. Each template step that resolves a URL must also mask the
# value this exact expression yields.
CI_DIR="$SCRIPT_DIR/../../ci"
mask_expr=$(sed -n "s/^ *encoded=\$(node -e '\(.*\)')\$/\1/p" "$CI_DIR/ux-eval.yml" | head -n1)
eq 'template mask expression found' "${mask_expr:+found}" found
masked=$(VERCEL_AUTOMATION_BYPASS_SECRET="$BYPASS_SECRET" "$REAL_NODE" -e "$mask_expr" 2>/dev/null)
eq 'template masks the credential as the printed URL encodes it' "$masked" 'offline%26canary'
case "$(cat "$FIXTURE_DIR/stdout")" in
  *"x-vercel-protection-bypass=$masked&"*) ok 'printed URL carries exactly the masked form' ;;
  *) bad 'printed URL carries exactly the masked form' ;;
esac
for template in ux-eval.yml:1 security.yml:2; do
  eq "every resolve step in ${template%:*} masks the encoded credential" \
    "$(grep -cF "encoded=\$(node -e '$mask_expr')" "$CI_DIR/${template%:*}")/$(grep -cF 'echo "::add-mask::$encoded"' "$CI_DIR/${template%:*}")" "${template#*:}/${template#*:}"
done

export REAL_READLINK REAL_STAT
REAL_READLINK=$(command -v readlink)
REAL_STAT=$(command -v stat)
cat > "$BIN/vercel" <<'STUB'
#!/usr/bin/env bash
echo inspected >> "$FIXTURE_DIR/cli.log"
printf '%s\n' "$*" >> "$FIXTURE_DIR/cli-args.log"
if out=$("$REAL_READLINK" "/proc/$$/fd/1" 2>/dev/null); then
  printf '%s %s\n' "$out" "$("$REAL_STAT" -c %a "${out%/*}")" >> "$FIXTURE_DIR/cli-out.log"
fi
if [[ "${HANG_INSPECT:-0}" == 1 ]]; then
  exec sleep 30
fi
printf '%s\n' "$EXPECTED_PROBE_URL"
exit "${CLI_EXIT:-0}"
STUB
chmod +x "$BIN/vercel"

reset_case cli-plain
echo '[]' > "$FIXTURE_DIR/deployments.json"
run_case 'plain lookup can use a successful CLI result' 0 "$DEPLOY_URL" "$DEPLOY_CALLS" ''
if [[ -s "$FIXTURE_DIR/cli-out.log" ]]; then
  cli_out=$(cat "$FIXTURE_DIR/cli-out.log")
  case "$cli_out" in
    "$CASE_TMPDIR"/preview-url.??????/inspect.out\ 700) ok 'CLI output goes to a private mktemp directory' ;;
    *) bad "CLI output goes to a private mktemp directory (got '$cli_out')" ;;
  esac
else
  ok 'CLI output path not observable on this host (no /proc)'
fi

reset_case cli-capped
echo '[]' > "$FIXTURE_DIR/deployments.json"
CASE_TIMEOUT=20
run_case 'one CLI attempt cannot hold the whole lookup budget' 0 "$DEPLOY_URL" "$DEPLOY_CALLS" ''
eq 'CLI wait is capped at 10s' "$(cat "$FIXTURE_DIR/cli-args.log")" "inspect $FIXTURE_SHA --wait --timeout 10s"

reset_case cli-no-scratch
echo '[]' > "$FIXTURE_DIR/deployments.json"
: > "$FIXTURE_DIR/cli.log"
rmdir "$CASE_TMPDIR"
CASE_TMPDIR="$FIXTURE_DIR/missing-tmp"
run_case 'CLI fallback is skipped without a private scratch directory' 1 '' "$DEPLOY_CALLS" 'no preview URL'
eq 'no CLI run without a private scratch directory' "$(cat "$FIXTURE_DIR/cli.log")" ''

reset_case cli-failed
echo '[]' > "$FIXTURE_DIR/deployments.json"
export CLI_EXIT=1
run_case 'failed CLI output is ignored' 1 '' "$DEPLOY_CALLS" 'no preview URL'
unset CLI_EXIT

for mode in probe bypass; do
  reset_case "cli-unverified-$mode"
  echo '[]' > "$FIXTURE_DIR/deployments.json"
  : > "$FIXTURE_DIR/cli.log"
  BYPASS_SECRET=fixture-only
  run_case "unverified CLI cannot supply --$mode" 1 '' "$WITHOUT_CHECKS_EMPTY" 'no preview URL' "--$mode"
  eq "--$mode skips unverified CLI output" "$(cat "$FIXTURE_DIR/cli.log")" ''
  eq "--$mode makes no unverified request" "$(cat "$FIXTURE_DIR/curl.log")" ''
done

reset_case inspect-hang
export HANG_INSPECT=1
echo '[]' > "$FIXTURE_DIR/deployments.json"
CASE_TIMEOUT=2
hang_started=$SECONDS
run_case 'inspect cannot outlive the lookup deadline' 1 '' "$DEPLOY_CALLS" 'no preview URL'
if [[ $((SECONDS - hang_started)) -lt 10 ]]; then
  ok 'inspect hang is bounded by the lookup deadline'
else
  bad 'inspect hang is bounded by the lookup deadline'
fi

reset_case head-moved-during-wait
export SECOND_HEAD_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
BYPASS_SECRET=offline-canary
head_calls="$FIRST_VERIFIED"$'\n''pr view 376 -R fixture/repo --json headRefOid -q .headRefOid'
run_case 'head changed during the wait is not probed' 1 '' "$head_calls" 'PR head changed' --bypass --probe
eq 'superseded head receives no HTTP request' "$(cat "$FIXTURE_DIR/curl-attempts.log")" ''

reset_case head-moved-before-redirect
export SECOND_HEAD_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa HEAD_CHANGES_AT=3
BYPASS_SECRET=offline-canary
EXPECTED_PROBE_URL="$DEPLOY_URL?x-vercel-protection-bypass=$BYPASS_SECRET"
HTTP_CODE=307
REDIRECT_LOCATION="$DEPLOY_URL/en"
REDIRECT_TO="$DEPLOY_URL/en?x-vercel-protection-bypass=$BYPASS_SECRET"
run_case 'head changed during the probe stops before the next request' 1 '' "$FIRST_VERIFIED"$'\n'"$recheck_line" 'PR head changed' --bypass --probe
eq 'superseded head gets no redirect follow-up' "$(wc -l < "$FIXTURE_DIR/curl-attempts.log" | tr -d ' ')" 1

reset_case head-moved-before-output
export SECOND_HEAD_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa HEAD_CHANGES_AT=3
BYPASS_SECRET=offline-canary
EXPECTED_PROBE_URL="$DEPLOY_URL?x-vercel-protection-bypass=$BYPASS_SECRET"
run_case 'head changed after the probe prints no URL' 1 '' "$FIRST_VERIFIED"$'\n'"$recheck_line" 'PR head changed' --bypass --probe
eq 'one probe before the head changed' "$(wc -l < "$FIXTURE_DIR/curl-attempts.log" | tr -d ' ')" 1

VARS_TOKEN=fixture-variables-token
VIEW_CALL='pr view 376 -R fixture/repo --json headRefOid -q .headRefOid'
REPO_CALL='repo view -R fixture/repo --json nameWithOwner -q .nameWithOwner'
VAR_CALL="api repos/fixture/repo/actions/variables/VERCEL_PREVIEW_ORIGIN_376_$FIXTURE_SHA --jq .value"
LIST_CALL='api repos/fixture/repo/actions/variables?per_page=1 --jq .total_count'
# owner/name is resolved once per run, so later passes have no repo view.
LOOKUP_101="api repos/fixture/repo/deployments?sha=$FIXTURE_SHA&per_page=100"$'\n'"api repos/fixture/repo/deployments/101/statuses --jq $VERIFIED_QUERY"

ci_origin_case() {
  reset_case "$1"
  export CI=true GIBSON_PREVIEW_VARIABLES_TOKEN="$VARS_TOKEN" EXPECTED_VARIABLES_TOKEN="$VARS_TOKEN"
  export FAKE_CLOCK="$FIXTURE_DIR/clock"
  printf '%s\n' 1000000 > "$FAKE_CLOCK"
  : > "$FIXTURE_DIR/sleep.log"
  : > "$FIXTURE_DIR/token.log"
  : > "$FIXTURE_DIR/list-token.log"
  mkdir -p "$FIXTURE_DIR/variables"
  BYPASS_SECRET=offline-canary
  EXPECTED_PROBE_URL="$DEPLOY_URL?x-vercel-protection-bypass=offline-canary"
}
token_not_leaked() {
  if grep -Fq "$VARS_TOKEN" "$FIXTURE_DIR/stdout" "$FIXTURE_DIR/stderr" "$GH_LOG"; then
    bad "$1: variables token not printed"
  else
    ok "$1: variables token not printed"
  fi
}

ci_origin_case origin-arrives-after-failed-poll
unset VERCEL_TRUSTED_PREVIEW_ORIGIN
export VARIABLE_FROM_READ=2
CASE_TIMEOUT=20
printf '{"value":"%s"}\n' "$DEPLOY_URL" > "$FIXTURE_DIR/variables/VERCEL_PREVIEW_ORIGIN_376_$FIXTURE_SHA"
origin_calls="$VIEW_CALL"$'\n'"$REPO_CALL"$'\n'"$VAR_CALL"$'\n'"$LIST_CALL"$'\n'"$VAR_CALL"$'\n'"$LOOKUP_101"
run_case 'CI reads a per-head origin that appears after a failed poll' 0 "$EXPECTED_PROBE_URL&x-vercel-set-bypass-cookie=true" "$origin_calls" '' --bypass --probe
eq 'per-head origin: two variable reads' "$(cat "$FIXTURE_DIR/variable-read.count")" 2
eq 'per-head origin: one poll interval between reads' "$(cat "$FIXTURE_DIR/sleep.log")" 5
eq 'per-head origin: both reads use the variables token' "$(cat "$FIXTURE_DIR/token.log")" $'variables-token\nvariables-token'
eq 'per-head origin: the 404 was confirmed with the variables token' "$(cat "$FIXTURE_DIR/list-token.log")" variables-token
eq 'per-head origin: one probe, after the origin appeared' "$(wc -l < "$FIXTURE_DIR/curl-attempts.log" | tr -d ' ')" 1
token_not_leaked 'per-head origin'

ci_origin_case origin-replaces-shared
VERCEL_TRUSTED_PREVIEW_ORIGIN="$LAST_URL"
printf '{"value":"%s"}\n' "$DEPLOY_URL" > "$FIXTURE_DIR/variables/VERCEL_PREVIEW_ORIGIN_376_$FIXTURE_SHA"
replace_calls="$VIEW_CALL"$'\n'"$REPO_CALL"$'\n'"$VAR_CALL"$'\n'"$LOOKUP_101"
run_case 'per-head origin replaces a shared origin' 0 "$EXPECTED_PROBE_URL&x-vercel-set-bypass-cookie=true" "$replace_calls" '' --bypass --probe

ci_origin_case origin-still-missing
unset VERCEL_TRUSTED_PREVIEW_ORIGIN
CASE_TIMEOUT=7
missing_calls="$VIEW_CALL"$'\n'"$REPO_CALL"$'\n'"$VAR_CALL"$'\n'"$LIST_CALL"$'\n'"$VAR_CALL"$'\n'"$LIST_CALL"
run_case 'CI keeps waiting when the per-head origin never appears' 1 '' "$missing_calls" 'exact HTTPS VERCEL_TRUSTED_PREVIEW_ORIGIN' --bypass --probe
eq 'missing origin sends no HTTP request' "$(cat "$FIXTURE_DIR/curl-attempts.log")" ''

ci_origin_case origin-read-denied
VERCEL_TRUSTED_PREVIEW_ORIGIN="$DEPLOY_URL"
export VARIABLE_READ_ERROR=1
CASE_TIMEOUT=7
printf '{"value":"%s"}\n' "$LAST_URL" > "$FIXTURE_DIR/variables/VERCEL_PREVIEW_ORIGIN_376_$FIXTURE_SHA"
denied_calls="$VIEW_CALL"$'\n'"$REPO_CALL"$'\n'"$VAR_CALL"$'\n'"$VAR_CALL"
run_case 'a failed variable read does not fall back to the shared origin' 1 '' "$denied_calls" 'GIBSON_PREVIEW_VARIABLES_TOKEN needs Variables: read' --bypass --probe
eq 'failed variable read sends no HTTP request' "$(cat "$FIXTURE_DIR/curl-attempts.log")" ''
token_not_leaked 'failed variable read'

# GitHub answers 404 both for an absent variable and for a repository the
# token cannot see. The shared origin has a matching success, and the per-head
# variable exists but is invisible to this token.
ci_origin_case origin-repo-hidden
VERCEL_TRUSTED_PREVIEW_ORIGIN="$DEPLOY_URL"
export VARIABLES_LIST_ERROR=1 VARIABLE_FROM_READ=99
CASE_TIMEOUT=7
printf '{"value":"%s"}\n' "$LAST_URL" > "$FIXTURE_DIR/variables/VERCEL_PREVIEW_ORIGIN_376_$FIXTURE_SHA"
run_case 'a 404 from a token that cannot list variables does not fall back to the shared origin' 1 '' "$missing_calls" 'GIBSON_PREVIEW_VARIABLES_TOKEN needs Variables: read' --bypass --probe
eq 'unconfirmed 404 sends no HTTP request' "$(cat "$FIXTURE_DIR/curl-attempts.log")" ''
eq 'unconfirmed 404: both confirmations use the variables token' "$(cat "$FIXTURE_DIR/list-token.log")" $'variables-token\nvariables-token'
token_not_leaked 'unconfirmed 404'

ci_origin_case origin-no-token-empty
unset VERCEL_TRUSTED_PREVIEW_ORIGIN GIBSON_PREVIEW_VARIABLES_TOKEN
run_case 'CI without a variables token stops at once when no origin is set' 1 '' '' 'exact HTTPS VERCEL_TRUSTED_PREVIEW_ORIGIN' --bypass --probe

ci_origin_case origin-no-token-shared
unset GIBSON_PREVIEW_VARIABLES_TOKEN
run_case 'CI without a variables token uses the startup origin' 0 "$EXPECTED_PROBE_URL&x-vercel-set-bypass-cookie=true" "$FIRST_VERIFIED" '' --bypass --probe
eq 'no variable read without a variables token' "$(cat "$FIXTURE_DIR/token.log")" ''

retry_case() {
  reset_case "$1"
  export FAKE_CLOCK="$FIXTURE_DIR/clock" MID_RECHECKS=1
  printf '%s\n' 1000000 > "$FAKE_CLOCK"
  : > "$FIXTURE_DIR/sleep.log"
  BYPASS_SECRET=offline-canary
  EXPECTED_PROBE_URL="$DEPLOY_URL?x-vercel-protection-bypass=offline-canary"
}
retry_calls="$FIRST_VERIFIED"$'\n'"$VIEW_CALL"$'\n'"$LOOKUP_101"

for first in 503 transport; do
  retry_case "probe-retry-$first"
  if [[ "$first" == transport ]]; then
    export FIRST_CURL_EXIT=7 FIRST_HTTP_CODE=000
  else
    export FIRST_HTTP_CODE=503
  fi
  CASE_TIMEOUT=20
  run_case "a $first answer from a new deployment is probed again" 0 "$EXPECTED_PROBE_URL&x-vercel-set-bypass-cookie=true" "$retry_calls" '' --bypass --probe
  eq "retry after $first: one poll interval, then a second probe" "$(cat "$FIXTURE_DIR/sleep.log")/$(wc -l < "$FIXTURE_DIR/curl-attempts.log" | tr -d ' ')" 5/2
done

retry_case probe-retry-exhausted
HTTP_CODE=503
CASE_TIMEOUT=7
run_case 'a preview that keeps answering 503 is never printed' 1 '' "$retry_calls" 'did not respond with HTTP 2xx (last HTTP 503)' --bypass --probe
eq 'retry stops at the lookup deadline' "$(cat "$FIXTURE_DIR/sleep.log")/$(wc -l < "$FIXTURE_DIR/curl-attempts.log" | tr -d ' ')" 5/2

reset_case rejected-message
export FAKE_CLOCK="$FIXTURE_DIR/clock"
printf '%s\n' 1000000 > "$FAKE_CLOCK"
HTTP_CODE=404
CASE_TIMEOUT=20
run_case 'rejected probe names HTTP 2xx' 1 '' "$FIRST_VERIFIED" 'HTTP 2xx' --probe
eq 'a 404 is not retried' "$(wc -l < "$FIXTURE_DIR/curl-attempts.log" | tr -d ' ')" 1

printf 'preview-url.test.sh: %s passed, %s failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
