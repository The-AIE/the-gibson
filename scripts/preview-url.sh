#!/usr/bin/env bash
# preview-url.sh — resolve PR Vercel preview URL (docs/07, docs/12)
set -euo pipefail

usage() {
  cat <<'EOF'
preview-url.sh — resolve a pull request's Vercel preview URL

WHAT IT DOES
  Looks up GitHub deployment statuses for the PR head SHA and prints the
  first matching Vercel preview environment URL. Plain URL lookup may fall
  back to `vercel inspect`. Probes use a SHA-scoped GitHub deployment and
  accept a final HTTPS 2xx. A public probe can follow same-origin redirects.
  Without an explicit trusted origin, a public probe
  requires a Vercel bot status and a direct vercel.app preview host.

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
  checks=$(gh pr checks "$PR" "${REPO_ARGS[@]}" --json name,state,link,description 2>/dev/null) || return 1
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

# 2) deployments API for the repo
try_deployments() {
  local full
  full=$(gh repo view "${REPO_ARGS[@]}" --json nameWithOwner -q .nameWithOwner 2>/dev/null)
  [[ -n "$full" ]] || return 1
  gh api "repos/${full}/deployments?sha=${SHA}&per_page=10" 2>/dev/null \
    | node -e '
      let d=""; process.stdin.on("data",c=>d+=c); process.stdin.on("end",()=>{
        try {
          const arr=JSON.parse(d);
          const ids=arr.map(x=>x.id);
          process.stdout.write(ids.join("\n"));
        } catch(e) {}
      });
    ' | while IFS= read -r id || [[ -n "$id" ]]; do
        [[ -z "$id" ]] && continue
        # Only a deployment whose latest status is success has a URL worth
        # testing. GitHub lists statuses newest first, so an older success
        # behind a newer pending or failed status does not count.
        if [[ "$BYPASS" -eq 1 || "$PROBE" -eq 1 ]]; then
          local latest state vercel_publisher candidate authorized
          latest=$(gh api "repos/${full}/deployments/${id}/statuses" \
            --jq '.[0] | [.state, (.creator.login == "vercel[bot]" and .creator.type == "Bot"), ((.environment_url | select(type == "string" and length > 0)) // .target_url // "")] | @tsv' 2>/dev/null) || return 1
          IFS=$'\t' read -r state vercel_publisher candidate <<< "$latest"
          if [[ -z "${VERCEL_TRUSTED_PREVIEW_ORIGIN:-}" && "$vercel_publisher" != true ]]; then continue; fi
          # An unidentifiable newer deployment cannot give way to an older success.
          [[ -n "$candidate" ]] || return 1
          # A pending replacement may publish only a dashboard link. Its origin
          # cannot establish that it is unrelated to the intended deployment.
          [[ "$state" == success ]] || return 1
          authorized=$(verified_url "$candidate") || continue
          printf '%s\n' "$authorized"
          return 0
        fi
        url=$(gh api "repos/${full}/deployments/${id}/statuses" \
          --jq '.[0] | select(.state == "success") | (.environment_url | select(type == "string" and length > 0)) // .target_url // empty' 2>/dev/null || true)
        if [[ -n "$url" && "$url" != "null" ]]; then
          echo "$url"
          return 0
        fi
      done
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

if [[ "$BYPASS" -eq 1 ]]; then
  [[ -n "${VERCEL_AUTOMATION_BYPASS_SECRET:-}" ]] || die "--bypass needs VERCEL_AUTOMATION_BYPASS_SECRET"
fi
if [[ "$BYPASS" -eq 1 || "$PROBE" -eq 1 ]]; then
  verified_url || die "an exact HTTPS VERCEL_TRUSTED_PREVIEW_ORIGIN from the trusted CI caller is required"
fi

SHA=$(gh pr view "$PR" "${REPO_ARGS[@]}" --json headRefOid -q .headRefOid)
[[ -n "$SHA" ]] || die "could not resolve head SHA for PR $PR"
if [[ -n "${GIBSON_EXPECTED_PREVIEW_SHA:-}" && "$SHA" != "$GIBSON_EXPECTED_PREVIEW_SHA" ]]; then
  die "PR head changed since this evaluation was requested"
fi

deadline=$(( $(date +%s) + TIMEOUT ))
while [[ $(date +%s) -lt $deadline ]]; do
  url=""
  # Plain lookup keeps its fast path. Active probes and credentials require a
  # successful deployment status on the exact PR head, even if a check is green.
  if [[ "$PROBE" -eq 0 && "$BYPASS" -eq 0 ]]; then
    url=$(try_checks || true)
  fi
  if [[ -z "$url" ]]; then
    url=$(try_deployments || true)
  fi
  # Human-readable CLI output can supply a plain lookup result only.
  if [[ -z "$url" && "$PROBE" -eq 0 && "$BYPASS" -eq 0 ]] && command -v vercel >/dev/null; then
    if inspected=$(vercel inspect "$SHA" --wait 2>/dev/null); then
      url=$(awk '/https:\/\// {print $NF; exit}' <<< "$inspected")
    fi
  fi
  if [[ -n "${url:-}" ]]; then
    if [[ "$PROBE" -eq 1 ]]; then
      command -v curl >/dev/null 2>&1 || die "curl required for --probe"
      origin_url="$url"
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
            [[ "$BYPASS" -eq 0 ]] || die "protected preview returned a redirect"
            [[ "$result" == *$'\n'* && "$redirects" -lt 5 ]] || die "preview redirect has no usable destination or exceeded the redirect limit"
            url=$(node -e '
              try {
                const target = new URL(process.argv[2]);
                if (target.origin !== new URL(process.argv[1]).origin || target.username || target.password) process.exit(1);
                target.hash = "";
                process.stdout.write(target.href);
              } catch { process.exit(1); }
            ' "$origin_url" "${result#*$'\n'}") || die "preview redirected outside its verified origin"
            redirects=$((redirects + 1))
            ;;
          *) die "preview did not respond with HTTP 200–399 — do not grade an unreachable target" ;;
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

if [[ "$BYPASS" -eq 1 ]]; then
  die "no preview URL with a current successful deployment matching VERCEL_TRUSTED_PREVIEW_ORIGIN for PR $PR"
fi
die "no preview URL for PR $PR (sha $SHA) within ${TIMEOUT}s — do not invent one"
