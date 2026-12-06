#!/usr/bin/env bash
# preview-url.sh — resolve PR Vercel preview URL (docs/07, docs/12)
set -euo pipefail

usage() {
  cat <<'EOF'
preview-url.sh — resolve a pull request's Vercel preview URL

WHAT IT DOES
  Looks up GitHub deployment statuses for the PR head SHA and prints the
  first matching Vercel preview environment URL. Plain URL lookup may fall
  back to `vercel inspect`, and that fallback cannot run past the remaining
  timeout. Probes use a SHA-scoped GitHub deployment and accept a final
  HTTPS 2xx. A probe can follow same-origin redirects. A protected probe
  puts the bypass parameter back on that same origin and refuses any other
  redirect. Without an explicit trusted origin, a public probe requires a
  Vercel bot status and a direct vercel.app preview host.

  Only a deployment whose latest status is **success** counts. A queued, building,
  or failed deployment has no URL worth testing, and returning its target_url is
  how a UX run ends up grading a Vercel error page.

WHY
  UX eval and DAST must target the live preview, never a guess (docs/07 rule zero).

  Two failure modes this exists to prevent (L-012):
    - Returning a URL before the deployment is READY, so the gate tests a 404.
    - Returning a URL behind Vercel Deployment Protection, so every request is a
      401 login page and the gate "passes" against nothing.

RISKS
  - Needs gh auth and a PR that has a deployment.
  - May return empty if Vercel hasn't finished — retry, don't invent a URL.
  - Read-only.

ENVIRONMENT
  VERCEL_AUTOMATION_BYPASS_SECRET  with --bypass, appended as the protection
                                   bypass query parameters so CI can actually
                                   fetch a protected preview. The printed URL
                                   then contains the secret — mask it before it
                                   reaches a log (`::add-mask::` in Actions) and
                                   never post it in a PR comment.
  GIBSON_EXPECTED_PREVIEW_SHA      PR head from the trusted CI event. A stale run
                                   stops before it can discover a deployment.
  VERCEL_TRUSTED_PREVIEW_ORIGIN    exact HTTPS origin supplied by trusted CI for
                                   this PR. Required with --bypass.
  CI                               when set, the default timeout is 300s rather
                                   than 120s — a cold Vercel build routinely
                                   takes more than two minutes.

USAGE
  preview-url.sh <pr-number> [--repo org/name] [--timeout SEC] [--bypass] [--probe]
  preview-url.sh --help

  --bypass  append the Vercel automation bypass parameters (needs the secret)
  --probe   verify the final response before printing the URL; requires curl and HTTP 2xx.
            A 401/403 is reported as
            protection rather than returned, so the caller fails loudly instead
            of grading a login page

EXAMPLES
  export BASE_URL="$(./scripts/preview-url.sh 123)"
  BASE_URL="$BASE_URL" npx playwright test
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" || $# -lt 1 ]]; then
  usage
  [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]] && exit 0
  exit 2
fi

PR="$1"
shift
REPO=""
TIMEOUT=${CI:+300}
TIMEOUT=${TIMEOUT:-120}
BYPASS=0
PROBE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) REPO="$2"; shift 2 ;;
    --timeout) TIMEOUT="$2"; shift 2 ;;
    --bypass) BYPASS=1; shift ;;
    --probe) PROBE=1; shift ;;
    *) echo "unknown: $1" >&2; usage; exit 2 ;;
  esac
done

die() { echo "preview-url.sh: ERROR: $*" >&2; exit 1; }
# gh for PR/deploy lookups; node for JSON filter pipelines (#192).
command -v gh >/dev/null 2>&1 || die "gh (GitHub CLI) required — install: https://cli.github.com/"
command -v node >/dev/null 2>&1 || die "node required to parse gh JSON output — install Node.js and put it on PATH"

REPO_ARGS=()
if [[ -n "$REPO" ]]; then
  REPO_ARGS=(-R "$REPO")
fi

# Try deployments via GraphQL / REST
# 1) status checks with target URL
try_checks() {
  local checks
  # `gh pr checks` exits 1 when any check failed and 8 while any check is
  # pending, including this job. The JSON is still the check list; only an
  # empty result means the fast path has nothing to read.
  checks=$(gh pr checks "$PR" "${REPO_ARGS[@]}" --json name,state,link,description 2>/dev/null || true)
  [[ -n "$checks" ]] || return 1
  printf '%s\n' "$checks" | node -e '
      let d=""; process.stdin.on("data",c=>d+=c); process.stdin.on("end",()=>{
        try {
          const arr=JSON.parse(d);
          // A check link is only usable when the check itself succeeded and the
          // link is the preview host, not a dashboard or details page.
          const passed=x=>String(x.state||"").toUpperCase()==="SUCCESS";
          const direct=u=>{
            try {
              const p=new URL(u);
              return p.protocol==="https:" && /\.vercel\.app$/i.test(p.hostname);
            } catch(e) { return false; }
          };
          const usable=arr.filter(x=>passed(x) && direct(x.link||""));
          for (const x of usable) {
            if (/preview|deployment/i.test(x.name+" "+(x.description||""))) {
              console.log(x.link); process.exit(0);
            }
          }
          if (usable.length) { console.log(usable[0].link); process.exit(0); }
        } catch(e) {}
        process.exit(1);
      });
    ' 2>/dev/null || true
}

# Latest status for one deployment. GitHub lists statuses newest-first.
# The fourth field is the GitHub environment name, so a pending replacement
# of the trusted project still blocks an older success in that environment
# while a different project's deployment can be skipped.
# Unit separator, not tab: a tab is IFS whitespace, so an empty URL would
# collapse and the environment name would be read as the candidate.
STATUS_JQ='.[0] | [(.state // ""), (if (.creator.login == "vercel[bot]" and .creator.type == "Bot") then "true" else "false" end), ((.environment_url | select(type == "string" and length > 0)) // .target_url // ""), (.environment // "")] | join("\u001f")'

blocking_env_has() {
  local name="$1" line
  [[ -n "$name" ]] || return 1
  while IFS= read -r line; do
    [[ "$line" == "$name" ]] && return 0
  done <<< "${blocking_envs:-}"
  return 1
}

remember_blocking_env() {
  local name="$1"
  [[ -n "$name" ]] || return 0
  blocking_env_has "$name" && return 0
  blocking_envs="${blocking_envs:-}${name}"$'\n'
}

# 2) deployments API for the repo
try_deployments() {
  local full id ids latest state vercel_publisher candidate environment_name authorized
  local blocking_envs=""
  full=$(gh repo view "${REPO_ARGS[@]}" --json nameWithOwner -q .nameWithOwner 2>/dev/null)
  [[ -n "$full" ]] || return 1
  ids=$(gh api "repos/${full}/deployments?sha=${SHA}&per_page=10" 2>/dev/null \
    | node -e '
      let d=""; process.stdin.on("data",c=>d+=c); process.stdin.on("end",()=>{
        try {
          const arr=JSON.parse(d);
          const ids=arr.map(x=>x.id);
          process.stdout.write(ids.join("\n"));
        } catch(e) {}
      });
    ') || return 1
  [[ -n "$ids" ]] || return 1
  while IFS= read -r id || [[ -n "$id" ]]; do
    [[ -z "$id" ]] && continue
    if ! latest=$(gh api "repos/${full}/deployments/${id}/statuses" --jq "$STATUS_JQ" 2>/dev/null); then
      # A failed status read on a credentialed or probed run is not "no URL".
      if [[ "$BYPASS" -eq 1 || "$PROBE" -eq 1 ]]; then
        return 1
      fi
      continue
    fi
    [[ -n "$latest" ]] || continue
    state=""
    vercel_publisher=""
    candidate=""
    environment_name=""
    IFS=$'\037' read -r state vercel_publisher candidate environment_name <<< "$latest" || true
    if [[ "$BYPASS" -eq 1 || "$PROBE" -eq 1 ]]; then
      authorized=""
      if [[ -n "${VERCEL_TRUSTED_PREVIEW_ORIGIN:-}" ]]; then
        # Newest-status-wins applies only to the trusted origin and to other
        # deployments in that same GitHub environment. A failed or pending
        # deployment of another project must not abort the search.
        if authorized=$(verified_url "$candidate" 2>/dev/null); then
          [[ "$state" == success ]] || return 1
          blocking_env_has "$environment_name" && return 1
          printf '%s\n' "$authorized"
          return 0
        fi
        remember_blocking_env "$environment_name"
        continue
      fi
      if [[ "$vercel_publisher" != true ]]; then continue; fi
      # With no trusted origin, a newer deployment that has no URL or is not
      # yet successful cannot give way to an older success.
      [[ -n "$candidate" ]] || return 1
      [[ "$state" == success ]] || return 1
      authorized=$(verified_url "$candidate") || continue
      printf '%s\n' "$authorized"
      return 0
    fi
    if [[ "$state" == success && -n "$candidate" && "$candidate" != null ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done <<< "$ids"
  return 1
}

# A bypass credential can only leave for the exact origin designated by the caller.
# With no candidate, validate configuration before making any network request.
verified_url() {
  node - "$BYPASS" "$@" <<'JS'
const rawOrigin = process.env.VERCEL_TRUSTED_PREVIEW_ORIGIN || "";
const bypass = process.argv[2] === "1";
const candidate = process.argv[3];

function httpsUrl(raw) {
  if (!/^https:\/\//i.test(raw) || /[\u0000-\u0020\u007f\\#]/.test(raw)) throw Error();
  const url = new URL(raw);
  if (url.protocol !== "https:" || url.username || url.password || url.hostname.includes("*")) throw Error();
  return url;
}

try {
  if (rawOrigin && !/^https:\/\/[^/?#@]+\/?$/i.test(rawOrigin)) throw Error();
  const trusted = rawOrigin ? httpsUrl(rawOrigin) : null;
  if (bypass && !trusted) throw Error();
  if (candidate === undefined) process.exit(0);
  const url = httpsUrl(candidate);
  if (trusted ? url.origin !== trusted.origin : (!url.hostname.endsWith(".vercel.app") || url.port)) process.exit(1);
  if (bypass) {
    url.searchParams.set("x-vercel-protection-bypass", process.env.VERCEL_AUTOMATION_BYPASS_SECRET);
    url.searchParams.delete("x-vercel-set-bypass-cookie");
  }
  process.stdout.write(url.origin + (url.pathname === "/" ? "" : url.pathname) + url.search);
} catch {
  process.exit(1);
}
JS
}

# Re-read the head immediately before a credential or a printed URL leaves.
# The check at startup does not cover a push that lands during the wait.
confirm_expected_head() {
  local current
  [[ -n "${GIBSON_EXPECTED_PREVIEW_SHA:-}" ]] || return 0
  current=$(gh pr view "$PR" "${REPO_ARGS[@]}" --json headRefOid -q .headRefOid 2>/dev/null) || die "could not resolve head SHA for PR $PR"
  [[ "$current" == "$GIBSON_EXPECTED_PREVIEW_SHA" ]] || die "PR head changed since this evaluation was requested"
}

# Actions `vars` is fixed when the job starts. The per-head origin is often
# published only after that, while this script is still polling. In CI, read
# the repository variable on each pass and let it replace a shared origin.
refresh_trusted_origin() {
  local full name value
  [[ -n "${CI:-}" ]] || return 0
  [[ -n "${SHA:-}" ]] || return 0
  full=$(gh repo view "${REPO_ARGS[@]}" --json nameWithOwner -q .nameWithOwner 2>/dev/null) || return 0
  [[ -n "$full" ]] || return 0
  name="VERCEL_PREVIEW_ORIGIN_${PR}_${SHA}"
  case "$name" in
    *[!A-Za-z0-9_]*) return 0 ;;
    [A-Za-z]*) ;;
    *) return 0 ;;
  esac
  value=$(gh api "repos/${full}/actions/variables/${name}" --jq .value 2>/dev/null || true)
  if [[ -n "$value" ]]; then
    export VERCEL_TRUSTED_PREVIEW_ORIGIN="$value"
  fi
}

if [[ "$BYPASS" -eq 1 ]]; then
  [[ -n "${VERCEL_AUTOMATION_BYPASS_SECRET:-}" ]] || die "--bypass needs VERCEL_AUTOMATION_BYPASS_SECRET"
fi
if [[ "$BYPASS" -eq 1 || "$PROBE" -eq 1 ]]; then
  # Outside CI a missing origin is a configuration error. In CI the per-head
  # variable may appear during the wait, so an empty origin is polled for.
  # A value that is already present and malformed still fails before any request.
  if [[ -n "${VERCEL_TRUSTED_PREVIEW_ORIGIN:-}" || -z "${CI:-}" ]]; then
    verified_url || die "an exact HTTPS VERCEL_TRUSTED_PREVIEW_ORIGIN from the trusted CI caller is required"
  fi
fi

SHA=$(gh pr view "$PR" "${REPO_ARGS[@]}" --json headRefOid -q .headRefOid)
[[ -n "$SHA" ]] || die "could not resolve head SHA for PR $PR"
if [[ -n "${GIBSON_EXPECTED_PREVIEW_SHA:-}" && "$SHA" != "$GIBSON_EXPECTED_PREVIEW_SHA" ]]; then
  die "PR head changed since this evaluation was requested"
fi

deadline=$(( $(date +%s) + TIMEOUT ))
while [[ $(date +%s) -lt $deadline ]]; do
  url=""
  if [[ "$BYPASS" -eq 1 || "$PROBE" -eq 1 ]]; then
    refresh_trusted_origin
    if ! verified_url; then
      if [[ -n "${VERCEL_TRUSTED_PREVIEW_ORIGIN:-}" ]]; then
        die "an exact HTTPS VERCEL_TRUSTED_PREVIEW_ORIGIN from the trusted CI caller is required"
      fi
      sleep 5
      continue
    fi
  fi
  # Plain lookup keeps its fast path. Active probes and credentials require a
  # successful deployment status on the exact PR head, even if a check is green.
  if [[ "$PROBE" -eq 0 && "$BYPASS" -eq 0 ]]; then
    url=$(try_checks || true)
  fi
  if [[ -z "$url" ]]; then
    url=$(try_deployments || true)
  fi
  # Human-readable CLI output can supply a plain lookup result only.
  # `vercel inspect` takes a deployment URL or id and defaults --wait to
  # three minutes, which can outlive this script's deadline. Bound the wait
  # and kill the process if the CLI ignores --timeout.
  if [[ -z "$url" && "$PROBE" -eq 0 && "$BYPASS" -eq 0 ]] && command -v vercel >/dev/null; then
    remaining=$((deadline - $(date +%s)))
    if [[ "$remaining" -gt 0 ]]; then
      inspect_out="${TMPDIR:-/tmp}/preview-url-inspect.$$.$RANDOM"
      : > "$inspect_out"
      vercel inspect "$SHA" --wait --timeout "${remaining}s" >"$inspect_out" 2>/dev/null &
      inspect_pid=$!
      inspect_started=$SECONDS
      inspect_status=0
      while kill -0 "$inspect_pid" 2>/dev/null; do
        if [[ $((SECONDS - inspect_started)) -ge "$remaining" ]]; then
          kill -TERM "$inspect_pid" 2>/dev/null || true
          kill_deadline=$((SECONDS + 2))
          while kill -0 "$inspect_pid" 2>/dev/null; do
            if [[ "$SECONDS" -ge "$kill_deadline" ]]; then
              kill -KILL "$inspect_pid" 2>/dev/null || true
              break
            fi
            sleep 1
          done
          wait "$inspect_pid" 2>/dev/null || true
          inspect_status=1
          break
        fi
        sleep 1
      done
      if [[ "$inspect_status" -eq 0 ]]; then
        wait "$inspect_pid" 2>/dev/null || inspect_status=$?
      fi
      if [[ "$inspect_status" -eq 0 && -s "$inspect_out" ]]; then
        inspected=$(cat "$inspect_out")
        url=$(awk '/https:\/\// {print $NF; exit}' <<< "$inspected")
      fi
      if command -v rm >/dev/null 2>&1; then
        rm -f "$inspect_out"
      fi
    fi
  fi
  if [[ -n "${url:-}" ]]; then
    confirm_expected_head
    if [[ "$PROBE" -eq 1 ]]; then
      command -v curl >/dev/null 2>&1 || die "curl required for --probe"
      probe_deadline=$((SECONDS + 30))
      redirects=0
      while :; do
        remaining=$((probe_deadline - SECONDS))
        if [[ "$remaining" -le 0 ]] || ! result=$(curl -q -s -o /dev/null -w '%{http_code}\n%{redirect_url}' --max-redirs 0 --max-time "$remaining" --globoff "$url" 2>/dev/null); then
          die "preview did not respond within 30s — do not grade an unreachable target"
        fi
        code=${result%%$'\n'*}
        case "$code" in
          401|403)
            die "preview is behind Vercel Deployment Protection (HTTP $code) — set VERCEL_AUTOMATION_BYPASS_SECRET and pass --bypass. A protected preview is a missing result, not a pass"
            ;;
          2[0-9][0-9]) break ;;
          3[0-9][0-9])
            [[ "$result" == *$'\n'* && "$redirects" -lt 5 ]] || die "preview redirect has no usable destination or exceeded the redirect limit"
            # Same-origin only. A protected redirect gets the bypass parameter
            # again; a different origin never receives it.
            url=$(PREVIEW_FOLLOW_BYPASS="$BYPASS" node -e '
              try {
                const current = new URL(process.argv[1]);
                const target = new URL(process.argv[2], current);
                if (target.origin !== current.origin || target.username || target.password) process.exit(1);
                target.hash = "";
                if (process.env.PREVIEW_FOLLOW_BYPASS === "1") {
                  const secret = process.env.VERCEL_AUTOMATION_BYPASS_SECRET || "";
                  if (!secret) process.exit(1);
                  target.searchParams.set("x-vercel-protection-bypass", secret);
                  target.searchParams.delete("x-vercel-set-bypass-cookie");
                }
                process.stdout.write(target.href);
              } catch { process.exit(1); }
            ' "$url" "${result#*$'\n'}") || die "preview redirected outside its verified origin"
            redirects=$((redirects + 1))
            ;;
          *) die "preview did not respond with HTTP 2xx — do not grade an unreachable target" ;;
        esac
      done
    fi
    # Browser callers need the cookie-setting redirect. A direct readiness
    # probe uses only the bypass parameter so it can observe the actual page.
    if [[ "$BYPASS" -eq 1 ]]; then url="$url&x-vercel-set-bypass-cookie=true"; fi
    printf '%s\n' "$url"
    exit 0
  fi
  sleep 5
done

if [[ "$BYPASS" -eq 1 && -z "${VERCEL_TRUSTED_PREVIEW_ORIGIN:-}" ]]; then
  die "an exact HTTPS VERCEL_TRUSTED_PREVIEW_ORIGIN from the trusted CI caller is required"
fi
if [[ "$BYPASS" -eq 1 ]]; then
  die "no preview URL with a current successful deployment matching VERCEL_TRUSTED_PREVIEW_ORIGIN for PR $PR"
fi
die "no preview URL for PR $PR (sha $SHA) within ${TIMEOUT}s — do not invent one"
