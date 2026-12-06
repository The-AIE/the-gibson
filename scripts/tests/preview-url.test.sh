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

export REAL_NODE REAL_JQ REAL_SLEEP FIXTURE_SHA FIXTURE_DIR GH_LOG STUB_PIDS
REAL_NODE=$(command -v node)
REAL_JQ=$(command -v jq)
REAL_SLEEP=$(command -v sleep)
FIXTURE_SHA=0123456789abcdef0123456789abcdef01234567
BIN="$ROOT/bin"
mkdir -p "$BIN"
for tool in bash date head cat awk; do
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
    if [[ "$count" -ge 2 && -n "${SECOND_HEAD_SHA:-}" ]]; then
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
  "api repos/fixture/repo/deployments?sha=$FIXTURE_SHA&per_page=10")
    cat "$FIXTURE_DIR/deployments.json"
    ;;
  api\ repos/fixture/repo/deployments/*/statuses)
    deployment_id=${2%/statuses}
    deployment_id=${deployment_id##*/}
    [[ "${3:-}" == --jq ]] || exit 92
    exec "$REAL_JQ" -r "$4" "$FIXTURE_DIR/$deployment_id.json"
    ;;
  api\ repos/fixture/repo/actions/variables/*)
    [[ "${3:-}" == --jq && "$4" == .value ]] || exit 92
    var_name=${2##*/}
    if [[ -f "$FIXTURE_DIR/variables/$var_name" ]]; then
      exec "$REAL_JQ" -r "$4" "$FIXTURE_DIR/variables/$var_name"
    fi
    echo 'variable not found' >&2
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
location="${REDIRECT_LOCATION:-${REDIRECT_TO:-}}"
if [[ -n "${REDIRECT_TO:-}" && "$request" == "$REDIRECT_TO" ]]; then
  code="$REDIRECT_CODE"
  location=""
elif [[ "$request" != "$EXPECTED_PROBE_URL" ]]; then
  exit 94
fi
echo 'curl verified URL with no automatic redirects' >> "$FIXTURE_DIR/curl.log"
if [[ "$CURL_EXIT" != 0 ]]; then printf '%s\n' "$EXPECTED_PROBE_URL" >&2; fi
printf '%s\n%s' "$code" "$location"
exit "$CURL_EXIT"
STUB

cat > "$BIN/sleep" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$$" >> "$STUB_PIDS"
exec "$REAL_SLEEP" "$@"
STUB
chmod +x "$BIN/gh" "$BIN/node" "$BIN/sleep" "$ROOT/curl-stub"

DEPLOY_URL=https://first-preview.vercel.app
CHECK_URL=https://check-preview.vercel.app
LAST_URL=https://last-preview.vercel.app
STATUS_QUERY='.[0] | [(.state // ""), (if (.creator.login == "vercel[bot]" and .creator.type == "Bot") then "true" else "false" end), ((.environment_url | select(type == "string" and length > 0)) // .target_url // ""), (.environment // "")] | join("\u001f")'
CHECK_CALLS=$'pr view 376 -R fixture/repo --json headRefOid -q .headRefOid\npr checks 376 -R fixture/repo --json name,state,link,description'
DEPLOY_CALLS="$CHECK_CALLS"$'\nrepo view -R fixture/repo --json nameWithOwner -q .nameWithOwner'
DEPLOY_CALLS="$DEPLOY_CALLS"$'\n'"api repos/fixture/repo/deployments?sha=$FIXTURE_SHA&per_page=10"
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
  unset CI HANG_INSPECT SECOND_HEAD_SHA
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
  run_with_wall_timeout 10 env PATH="$BIN" VERCEL_AUTOMATION_BYPASS_SECRET="$BYPASS_SECRET" \
    bash "$PREVIEW_URL_SCRIPT" 376 --repo fixture/repo --timeout "$CASE_TIMEOUT" "$@" \
    > "$FIXTURE_DIR/stdout" 2> "$FIXTURE_DIR/stderr"
  result=$?
  eq "$name: exit" "$result" "$expected_exit"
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
  # A chosen URL is re-checked against the trusted head before it is probed
  # or printed. Call lists name the lookup; this one extra view is that check.
  if [[ "$compared" == "$expected_calls"$'\n'"$recheck_line" ]]; then
    compared="$expected_calls"
  fi
  eq "$name: exact gh calls" "$compared" "$expected_calls"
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
    run_case 'follow verified public redirect to 200' 0 "$REDIRECT_TO" "$FIRST_VERIFIED" '' --probe
  else
    run_case 'public redirect ending at a login wall fails' 1 '' "$FIRST_VERIFIED" 'Vercel Deployment Protection' --probe
  fi
done
reset_case public-bracketed-redirect
HTTP_CODE=302
REDIRECT_TO="$DEPLOY_URL/search?filter[state]=active"
run_case 'follow same-origin redirect with a literal bracketed query' 0 "$REDIRECT_TO" "$FIRST_VERIFIED" '' --probe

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

reset_case multiple-projects
printf '[{"state":"success","environment_url":"","target_url":"%s"}]\n' "$DEPLOY_URL" > "$FIXTURE_DIR/101.json"
printf '[{"state":"success","environment_url":"","target_url":"%s"}]\n' "$LAST_URL" > "$FIXTURE_DIR/102.json"
VERCEL_TRUSTED_PREVIEW_ORIGIN="$LAST_URL"
BYPASS_SECRET=offline-canary
EXPECTED_PROBE_URL="$LAST_URL?x-vercel-protection-bypass=offline-canary"
run_case 'skip an unrelated deployment before the trusted origin' 0 "$EXPECTED_PROBE_URL&x-vercel-set-bypass-cookie=true" "$BOTH_VERIFIED" '' --bypass --probe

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
run_case 'protected probe follows a same-origin redirect and keeps the bypass parameter' 0 "$REDIRECT_TO&x-vercel-set-bypass-cookie=true" "$FIRST_VERIFIED" '' --bypass --probe
eq 'protected curl does not follow redirects itself' "$(cat "$FIXTURE_DIR/curl.log")" $'curl verified URL with no automatic redirects\ncurl verified URL with no automatic redirects'

reset_case protected-relative-redirect
BYPASS_SECRET=offline-canary
EXPECTED_PROBE_URL="$DEPLOY_URL?x-vercel-protection-bypass=$BYPASS_SECRET"
HTTP_CODE=308
REDIRECT_LOCATION='/en'
REDIRECT_TO="$DEPLOY_URL/en?x-vercel-protection-bypass=$BYPASS_SECRET"
run_case 'protected probe resolves a relative redirect on the trusted origin' 0 "$REDIRECT_TO&x-vercel-set-bypass-cookie=true" "$FIRST_VERIFIED" '' --bypass --probe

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

cat > "$BIN/vercel" <<'STUB'
#!/usr/bin/env bash
echo inspected >> "$FIXTURE_DIR/cli.log"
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

reset_case origin-arrives-during-wait
unset VERCEL_TRUSTED_PREVIEW_ORIGIN
export CI=true
BYPASS_SECRET=offline-canary
mkdir -p "$FIXTURE_DIR/variables"
printf '{"value":"%s"}\n' "$DEPLOY_URL" > "$FIXTURE_DIR/variables/VERCEL_PREVIEW_ORIGIN_376_$FIXTURE_SHA"
EXPECTED_PROBE_URL="$DEPLOY_URL?x-vercel-protection-bypass=offline-canary"
origin_calls='pr view 376 -R fixture/repo --json headRefOid -q .headRefOid'
origin_calls="$origin_calls"$'\n''repo view -R fixture/repo --json nameWithOwner -q .nameWithOwner'
origin_calls="$origin_calls"$'\n'"api repos/fixture/repo/actions/variables/VERCEL_PREVIEW_ORIGIN_376_$FIXTURE_SHA --jq .value"
origin_calls="$origin_calls"$'\n''repo view -R fixture/repo --json nameWithOwner -q .nameWithOwner'
origin_calls="$origin_calls"$'\n'"api repos/fixture/repo/deployments?sha=$FIXTURE_SHA&per_page=10"
origin_calls="$origin_calls"$'\n'"api repos/fixture/repo/deployments/101/statuses --jq $VERIFIED_QUERY"
origin_calls="$origin_calls"$'\n''pr view 376 -R fixture/repo --json headRefOid -q .headRefOid'
run_case 'CI reads a per-head origin published during the wait' 0 "$EXPECTED_PROBE_URL&x-vercel-set-bypass-cookie=true" "$origin_calls" '' --bypass --probe

reset_case origin-still-missing
unset VERCEL_TRUSTED_PREVIEW_ORIGIN
export CI=true
BYPASS_SECRET=offline-canary
CASE_TIMEOUT=2
missing_calls='pr view 376 -R fixture/repo --json headRefOid -q .headRefOid'
missing_calls="$missing_calls"$'\n''repo view -R fixture/repo --json nameWithOwner -q .nameWithOwner'
missing_calls="$missing_calls"$'\n'"api repos/fixture/repo/actions/variables/VERCEL_PREVIEW_ORIGIN_376_$FIXTURE_SHA --jq .value"
run_case 'CI keeps waiting when the per-head origin never appears' 1 '' "$missing_calls" 'exact HTTPS VERCEL_TRUSTED_PREVIEW_ORIGIN' --bypass --probe
eq 'missing origin sends no HTTP request' "$(cat "$FIXTURE_DIR/curl-attempts.log")" ''

reset_case rejected-message
HTTP_CODE=404
run_case 'rejected probe names HTTP 2xx' 1 '' "$FIRST_VERIFIED" 'HTTP 2xx' --probe

printf 'preview-url.test.sh: %s passed, %s failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
