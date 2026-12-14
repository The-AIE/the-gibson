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
  GIBSON_PREVIEW_VARIABLES_TOKEN   with CI set, a token with Variables: read on
                                   this repository. Each pass then re-reads
                                   VERCEL_PREVIEW_ORIGIN_<PR>_<head SHA>. The
                                   default GITHUB_TOKEN cannot read variables.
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

# mktemp creates the directory 0700, so another local user cannot place a
# symlink where CLI output or gh errors are written.
workdir=""
cleanup() {
  if [[ -n "$workdir" ]]; then rm -rf -- "$workdir" 2>/dev/null || true; fi
}
trap cleanup EXIT
ensure_workdir() {
  [[ -n "$workdir" ]] && return 0
  workdir=$(mktemp -d "${TMPDIR:-/tmp}/preview-url.XXXXXX" 2>/dev/null) || { workdir=""; return 1; }
}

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
# The fourth field is the GitHub environment name, so an in-progress
# replacement of the trusted project still blocks an older success in that
# environment while a different project's deployment can be skipped.
# A deployment with no statuses yields empty fields, which reads as an
# unstarted deployment in an unknown environment.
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

# A deployment that names no environment could be in any of them.
remember_blocker() {
  local name="$1"
  if [[ -z "$name" ]]; then
    blocking_unknown=1
    return 0
  fi
  blocking_env_has "$name" && return 0
  blocking_envs="${blocking_envs:-}${name}"$'\n'
}

trusted_blocked() {
  local name="$1"
  [[ "${blocking_unknown:-0}" -eq 1 ]] && return 0
  [[ -n "${blocking_envs:-}" ]] || return 1
  # A trusted success that names no environment may share one with any blocker.
  [[ -n "$name" ]] || return 0
  blocking_env_has "$name"
}

# A finished deployment is no longer about to replace anything. An empty
# state means the deployment has no status yet.
deployment_finished() {
  case "$1" in
    success|failure|error|inactive) return 0 ;;
    *) return 1 ;;
  esac
}

# owner/name cannot change during a run. It is resolved once, in the main
# shell, and reused by every pass.
FULL=""
resolve_repo() {
  [[ -n "$FULL" ]] && return 0
  FULL=$(gh repo view "${REPO_ARGS[@]}" --json nameWithOwner -q .nameWithOwner 2>/dev/null) || FULL=""
  [[ -n "$FULL" ]]
}

# 2) deployments API for the repo
try_deployments() {
  local full="$FULL" id ids latest state vercel_publisher candidate environment_name authorized
  local blocking_envs="" blocking_unknown=0
  [[ -n "$full" ]] || return 1
  # One page of 100, the API maximum. The trusted deployment and anything
  # that may replace it must both be on the page that is read.
  ids=$(gh api "repos/${full}/deployments?sha=${SHA}&per_page=100" 2>/dev/null \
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
        # Newest-status-wins applies to the trusted origin itself. Another
        # deployment blocks an older trusted success only while it is still in
        # progress and is in the same environment, or names none, because it
        # may be the trusted project's replacement. A finished deployment of
        # another project never blocks, even in a shared environment name.
        if authorized=$(verified_url "$candidate" 2>/dev/null); then
          [[ "$state" == success ]] || return 1
          trusted_blocked "$environment_name" && return 1
          printf '%s\n' "$authorized"
          return 0
        fi
        deployment_finished "$state" || remember_blocker "$environment_name"
        continue
      fi
      # A deployment with no status yet has no publisher to check. It may be
      # Vercel's replacement of an older success, so it holds this pass.
      [[ -n "$state" ]] || return 1
      if [[ "$vercel_publisher" != true ]]; then continue; fi
      # With no trusted origin there is no project identity. An in-progress
      # Vercel deployment may replace an older success, so wait for it. A
      # finished non-success, or a success with no URL, has nothing to grade
      # and does not stop the scan.
      deployment_finished "$state" || return 1
      [[ "$state" == success && -n "$candidate" ]] || continue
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
# published only after that, while this script is still polling. The
# variables API needs Variables: read, which GITHUB_TOKEN cannot be granted,
# so the read uses its own token and is skipped without one.
can_refresh_origin() {
  [[ -n "${CI:-}" && -n "${GIBSON_PREVIEW_VARIABLES_TOKEN:-}" ]]
}

# Returns 1 when the read failed for any reason other than "not found". That
# pass must not fall back to the startup origin, which the deployer may have
# overridden. GitHub also answers 404 for a repository the token cannot see,
# so a 404 counts as "not found" only when the same token can list this
# repository's variables.
origin_read_failed=0
per_head_origin_read=0
refresh_trusted_origin() {
  local name value err count
  origin_read_failed=0
  can_refresh_origin || return 0
  [[ "$per_head_origin_read" -eq 0 ]] || return 0
  [[ -n "${SHA:-}" ]] || return 0
  name="VERCEL_PREVIEW_ORIGIN_${PR}_${SHA}"
  case "$name" in
    *[!A-Za-z0-9_]*) return 0 ;;
    [A-Za-z]*) ;;
    *) return 0 ;;
  esac
  if ! ensure_workdir || ! resolve_repo; then
    origin_read_failed=1
    return 1
  fi
  if value=$(GH_TOKEN="$GIBSON_PREVIEW_VARIABLES_TOKEN" gh api "repos/${FULL}/actions/variables/${name}" --jq .value 2>"$workdir/variable.err"); then
    if [[ -n "$value" ]]; then
      export VERCEL_TRUSTED_PREVIEW_ORIGIN="$value"
      per_head_origin_read=1
    fi
    return 0
  fi
  err=$(<"$workdir/variable.err")
  if [[ "$err" == *"(HTTP 404)"* ]] \
    && count=$(GH_TOKEN="$GIBSON_PREVIEW_VARIABLES_TOKEN" gh api "repos/${FULL}/actions/variables?per_page=1" --jq .total_count 2>/dev/null) \
    && [[ "$count" =~ ^[0-9]+$ ]]; then
    return 0
  fi
  origin_read_failed=1
  return 1
}

ORIGIN_REQUIRED="an exact HTTPS VERCEL_TRUSTED_PREVIEW_ORIGIN from the trusted CI caller is required (setup: docs/13-adoption.md, Preview access)"
if [[ "$BYPASS" -eq 1 ]]; then
  [[ -n "${VERCEL_AUTOMATION_BYPASS_SECRET:-}" ]] || die "--bypass needs VERCEL_AUTOMATION_BYPASS_SECRET"
fi
if [[ "$BYPASS" -eq 1 || "$PROBE" -eq 1 ]]; then
  # A missing origin is a configuration error unless the per-head variable
  # can still appear during the wait. A value that is already present and
  # malformed fails before any request.
  if [[ -n "${VERCEL_TRUSTED_PREVIEW_ORIGIN:-}" ]] || ! can_refresh_origin; then
    verified_url || die "$ORIGIN_REQUIRED"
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
    if ! refresh_trusted_origin; then
      sleep 5
      continue
    fi
    if ! verified_url; then
      if [[ -n "${VERCEL_TRUSTED_PREVIEW_ORIGIN:-}" ]]; then
        die "$ORIGIN_REQUIRED"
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
    resolve_repo || true
    url=$(try_deployments || true)
  fi
  # Human-readable CLI output can supply a plain lookup result only.
  # `vercel inspect` takes a deployment URL or id and defaults --wait to
  # three minutes, which can outlive this script's deadline. Bound the wait
  # and kill the process if the CLI ignores --timeout. One attempt gets at
  # most 10s, so GitHub deployments are polled again while the CLI has nothing.
  if [[ -z "$url" && "$PROBE" -eq 0 && "$BYPASS" -eq 0 ]] && command -v vercel >/dev/null && ensure_workdir; then
    remaining=$((deadline - $(date +%s)))
    [[ "$remaining" -le 10 ]] || remaining=10
    if [[ "$remaining" -gt 0 ]]; then
      inspect_out="$workdir/inspect.out"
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
      rm -f -- "$inspect_out"
    fi
  fi
  if [[ -n "${url:-}" ]]; then
    if [[ "$PROBE" -eq 1 ]]; then
      command -v curl >/dev/null 2>&1 || die "curl required for --probe"
      probe_deadline=$((SECONDS + 30))
      redirects=0
      # Redirects are followed in probe_url. The printed URL stays the
      # verified deployment URL, not wherever the probe ended.
      probe_url="$url"
      probe_retry=""
      while :; do
        # Every request can carry the bypass credential. A check before each
        # one narrows, but cannot close, the race with a concurrent push.
        confirm_expected_head
        remaining=$((probe_deadline - SECONDS))
        if [[ "$remaining" -le 0 ]] || ! result=$(curl -q -s -o /dev/null -w '%{http_code}\n%{redirect_url}' --max-redirs 0 --max-time "$remaining" --globoff "$probe_url" 2>/dev/null); then
          probe_retry="preview did not respond to the probe — do not grade an unreachable target"
          break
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
            probe_url=$(PREVIEW_FOLLOW_BYPASS="$BYPASS" node -e '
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
            ' "$probe_url" "${result#*$'\n'}") || die "preview redirected outside its verified origin"
            redirects=$((redirects + 1))
            ;;
          5[0-9][0-9])
            probe_retry="preview did not respond with HTTP 2xx (last HTTP $code) — do not grade an unreachable target"
            break
            ;;
          *) die "preview did not respond with HTTP 2xx — do not grade an unreachable target" ;;
        esac
      done
      if [[ -n "$probe_retry" ]]; then
        # A 5xx or a transport error right after "success" is usually a cold
        # start. Look the deployment up and probe again while the budget
        # lasts. Nothing is printed without a 2xx.
        if [[ $(( $(date +%s) + 5 )) -ge "$deadline" ]]; then die "$probe_retry"; fi
        sleep 5
        continue
      fi
    fi
    confirm_expected_head
    # Browser callers need the cookie-setting redirect. A direct readiness
    # probe uses only the bypass parameter so it can observe the actual page.
    if [[ "$BYPASS" -eq 1 ]]; then url="$url&x-vercel-set-bypass-cookie=true"; fi
    printf '%s\n' "$url"
    exit 0
  fi
  sleep 5
done

if [[ "$origin_read_failed" -eq 1 ]]; then
  die "could not read VERCEL_PREVIEW_ORIGIN_${PR}_${SHA} — GIBSON_PREVIEW_VARIABLES_TOKEN needs Variables: read on this repository, and a token that cannot see the repository reads as "not found". The startup origin was not used because the deployer may have replaced it"
fi
if [[ "$BYPASS" -eq 1 && -z "${VERCEL_TRUSTED_PREVIEW_ORIGIN:-}" ]]; then
  die "$ORIGIN_REQUIRED"
fi
if [[ "$BYPASS" -eq 1 ]]; then
  die "no preview URL with a current successful deployment matching VERCEL_TRUSTED_PREVIEW_ORIGIN for PR $PR"
fi
die "no preview URL for PR $PR (sha $SHA) within ${TIMEOUT}s — do not invent one"
