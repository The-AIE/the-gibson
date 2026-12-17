#!/usr/bin/env node
// flaky-guard.mjs — flags the cheap ways of papering over a flaky test (#756).
//
// WHAT IT DOES
//   Reads the added lines of a diff (`git diff -U1 base...head`, or a saved
//   diff with --diff FILE) and reports three kinds of change inside test files
//   and test-runner config:
//     sleep  a fixed wait added to a test (sleep N, setTimeout(resolve, N), ...)
//     skip   a skip marker added to a test (.skip(, xit(, pytest skip, ...)
//     retry  a retry-until-green device (retryTimes, retries: N, --reruns, ...)
//   In runner manifests (package.json, pyproject.toml, pytest.ini, setup.cfg,
//   tox.ini, CI workflows) only the command-line retry devices are reported.
//   An agent that adds one of these is teaching the fleet to rerun instead of
//   fix. The rule is in playbooks/builder.md and playbooks/test-engineer.md:
//   find the root cause; if you cannot, quarantine with an issue link. A test
//   is never deleted to go green.
//
// WAIVER
//   A deliberate WAIT may carry `flaky-guard: allow <reason>` (reason of at
//   least 8 characters) on the same added line or on the line directly above
//   it (added, or unchanged context). A waiver with no reason is itself a
//   finding (waiver-no-reason). A waiver never covers a skip or a retry: the
//   rule forbids those outright, so they are reported with or without it.
//
// WHY / RISKS
//   Report-only first (docs/28: new checks are advisory, then promote after a
//   baseline). Only ADDED lines are read, so existing sleeps never fire and
//   deleted tests are test-integrity.mjs's job, not this script's. Matching is
//   by line pattern, not by parsing: a pattern can miss a rewritten form and
//   can fire on an unrelated word. The one multi-line form read is a timer
//   whose callback spans the following added lines. Diff text is inert data, matched and never
//   evaluated. Fixture, snapshot and markdown paths are not test code and are
//   ignored.
//
// USAGE
//   node scripts/flaky-guard.mjs [--base REF] [--head REF] [--format text|json]
//                                [--strict]
//   node scripts/flaky-guard.mjs --diff FILE      # offline: saved `git diff -U1`
//   Env: GIBSON_PR_BASE (default origin/main)
//   Under GITHUB_ACTIONS=true each finding is also a ::warning:: annotation
//   (on stderr with --format json, so stdout stays one JSON document).
//
// EXIT
//   0 no findings, or findings in report-only mode   1 findings with --strict
//   2 usage / git / read error

import { execFileSync } from "node:child_process";
import { readFileSync, realpathSync } from "node:fs";
import { fileURLToPath } from "node:url";

const GIT_TIMEOUT_MS = 30_000;
const GIT_MAX_BUFFER = 32 * 1024 * 1024;
const MAX_ANNOTATIONS = 50;
const SNIPPET_MAX = 120;
const MIN_REASON = 8;
const TIMER_JOIN_MAX = 40; // added lines read after an unclosed `setTimeout(`
// Matching cost grows faster than line length for a few patterns, and no
// hand-written test line is this long: longer lines are matched on a prefix.
const LINE_MAX = 2000;
const RUN_MAX = 2 * LINE_MAX;
const TIMER_CALLS_MAX = 8; // `setTimeout(` calls judged per line

/**
 * Where the DELAY (second top-level argument) of a `setTimeout(` call stands:
 * "numeric" a nonzero numeric literal, "open" the call does not close inside
 * `text` (its callback continues on later lines), "none" otherwise. A number
 * passed to a call inside the callback, as in `setTimeout(() => record(v, 42))`,
 * is not a delay, and `setTimeout(fn, 0)` is a yield, not a wait. Nesting,
 * string literals and comments are tracked so their commas and brackets are
 * not counted. Only calls that START before `limit` are judged.
 */
export function timerDelayState(text, limit = text.length) {
  const call = /\bsetTimeout\(/g;
  let open = false;
  let calls = 0;
  let m;
  while ((m = call.exec(text)) !== null && m.index < limit && calls++ < TIMER_CALLS_MAX) {
    let depth = 0;
    let quote = null;
    let args = 1;
    let delay = "";
    let closed = false;
    for (let i = call.lastIndex; i < text.length; i++) {
      const ch = text[i];
      if (quote) {
        if (ch === "\\") i += 1;
        else if (ch === quote) quote = null;
      } else if (ch === '"' || ch === "'" || ch === "`") {
        quote = ch;
      } else if (ch === "/" && (text[i + 1] === "*" || text[i + 1] === "/")) {
        // A comment is one span: its commas, brackets and digits are not code.
        const end = text.indexOf(text[i + 1] === "*" ? "*/" : "\n", i + 2);
        if (end < 0) break;
        i = text[i + 1] === "*" ? end + 1 : end;
        continue;
      } else if (ch === "(" || ch === "[" || ch === "{") {
        depth += 1;
      } else if (ch === ")" || ch === "]" || ch === "}") {
        if (depth === 0) { closed = true; break; }
        depth -= 1;
      } else if (ch === "," && depth === 0) {
        args += 1;
        if (args > 2) { closed = true; break; }
        continue;
      }
      if (args === 2) delay += ch;
    }
    if (/^\s*[\d_.]*[1-9]/.test(delay)) return "numeric";
    if (!closed) open = true;
  }
  return open ? "open" : "none";
}

/** True when a `setTimeout(` call that closes on this line has a nonzero numeric delay. */
export function timerHasNumericDelay(text) {
  return timerDelayState(text) === "numeric";
}

/** Timer pattern: `run` is the line plus the added lines that follow it. */
function timerIsSleep(text, run) {
  const state = timerDelayState(text);
  if (state !== "open" || !run) return state === "numeric";
  return timerDelayState(run, text.length) === "numeric";
}

// Closed pattern list. An entry carries a `re`, or a `match(text, run)`
// function where a regular expression cannot tell arguments apart. `cli` marks
// the command-line devices, the only ones read in a runner manifest.
// Extending it is a reviewed change to this file.
export const PATTERNS = [
  { id: "sleep", re: /(^|[\s;&|(`])sleep\s+(\d|\$)/, why: "fixed shell sleep in a test" },
  { id: "sleep", re: /\btime\.[Ss]leep\(/, why: "fixed sleep in a test" },
  { id: "sleep", re: /\bThread\.sleep\(/, why: "fixed sleep in a test" },
  { id: "sleep", re: /\basyncio\.sleep\(|\bthread::sleep\(/, why: "fixed sleep in a test" },
  { id: "sleep", match: timerIsSleep, why: "timer used as a sleep in a test" },
  { id: "sleep", re: /\bawait\s+setTimeout\(\s*[1-9]/, why: "timer used as a sleep in a test" },
  { id: "sleep", re: /\bawait\s+(sleep|delay|wait)\(\s*\d+/, why: "fixed wait in a test" },
  { id: "sleep", re: /(^|[^\w.$])(sleep|delay)\(\s*\.?\d/, why: "fixed wait in a test" },
  { id: "sleep", re: /\b(waitForTimeout|cy\.wait)\(\s*\d+/, why: "fixed wait in a test" },
  { id: "skip", re: /\b(it|test|describe|context|suite)\.(skip|skipIf|runIf|fixme)\b/, why: "skip marker added to a test" },
  { id: "skip", re: /\bthis\.skip\(\s*\)|^\s*pending\(/, why: "skip marker added to a test" },
  { id: "skip", re: /\bx(it|describe|test)\(/, why: "disabled test (x-prefixed)" },
  { id: "skip", re: /@pytest\.mark\.(skip|skipif|xfail)\b|\bpytest\.(skip|xfail)\(/, why: "skip marker added to a test" },
  { id: "skip", re: /\bunittest\.skip(If|Unless)?\b|\bt\.Skip(f|Now)?\(/, why: "skip marker added to a test" },
  { id: "skip", re: /@(Ignore|Disabled)\b/, why: "skip marker added to a test" },
  { id: "skip", re: /\{\s*skip\s*:\s*(?!false\b)\S/, why: "skip option added to a test" },
  { id: "retry", re: /\bjest\.retryTimes\(/, why: "retry-until-green device" },
  // `retries: 2`, `retry: 3` (Vitest), `"retries": 2`, `retries: process.env.CI ? 2 : 0`,
  // `retries: { runMode: 2 }` (Cypress): a nonzero digit before the next `,` or `}`.
  { id: "retry", re: /\bretr(y|ies)["']?\s*:\s*[^,}\n]*[1-9]/, why: "retry-until-green device" },
  { id: "retry", re: /\.retries\(\s*[1-9]/, why: "retry-until-green device" },
  // pip's own --retries is a download retry, not a test retry.
  { id: "retry", cli: true, re: /(?<!\bpip3?\s+(install|download)\b[^|;&]*)--(retries|reruns)(=|\s)\s*[1-9]|\brerunfailures\b|^\s*reruns\s*=\s*[1-9]/, why: "retry-until-green device" },
  { id: "retry", re: /@flaky\b|\bpytest\.mark\.flaky\b|\bflaky\(/, why: "test marked flaky instead of fixed" },
  { id: "retry", cli: true, re: /\b(until|while\s+!?)\s*((bash\s+\S*|npm\s+(run\s+)?|npx\s+|pnpm\s+|yarn\s+|go\s+)test|((npx|pnpm|yarn)\s+)?(pytest|vitest|jest)\b)/, why: "rerun loop around a test command" },
];

const WAIVER = /flaky-guard:\s*allow(\s+(\S[^\n]*))?/;

// These three lists feed both the path tests below and testPathspecs(), so the
// two cannot drift apart. Entries are plain names: no regex or glob characters.
const CODE_EXTS = ["mjs", "cjs", "js", "jsx", "ts", "tsx", "py", "rb", "go", "java", "kt", "rs", "sh", "bash", "zsh"];
const NOT_TEST_DIRS = ["fixtures", "__fixtures__", "__snapshots__"];
const TEST_DIRS = ["test", "tests", "__tests__", "e2e", "spec"];
const CODE_EXT = new RegExp(`\\.(${CODE_EXTS.join("|")})$`);
const NOT_TEST_CODE = new RegExp(`(^|/)(${NOT_TEST_DIRS.join("|")})/`);
const TEST_PATH = [
  new RegExp(`(^|/)(${TEST_DIRS.join("|")})/`),
  /\.(test|spec)\.[^/]+$/,
  /(^|\/)test_[^/]+\.py$/,
  /_test\.(go|py|rb)$/,
];
const TEST_CONFIG = /(^|\/)((playwright|jest|vitest|vite|cypress)\.config\.[^/]+|\.mocharc(\.[^/]+)?)$/;
// Runner manifests hold far more than test setup, so only `cli` patterns apply.
const RUNNER_MANIFEST = /(^|\/)(package\.json|pyproject\.toml|pytest\.ini|setup\.cfg|tox\.ini)$|(^|\/)\.github\/workflows\/[^/]+\.ya?ml$/;

/** "test" (test code or runner config), "manifest" (cli retry devices only), or null. */
export function fileKind(path) {
  if (NOT_TEST_CODE.test(path)) return null;
  if (TEST_CONFIG.test(path)) return "test";
  if (CODE_EXT.test(path) && TEST_PATH.some((re) => re.test(path))) return "test";
  return RUNNER_MANIFEST.test(path) ? "manifest" : null;
}

export function isTestFile(path) {
  return fileKind(path) === "test";
}

/**
 * Git pathspecs for the paths fileKind() accepts, so git never emits (and this
 * script never buffers) the diff of any other file. The set must not be
 * narrower than fileKind(): a path missed here is a test file that goes
 * unscanned. It is wider only where a glob `*` also matches an empty name
 * (`jest.config.`), and scan() still filters by fileKind(). `top` anchors at
 * the repo root whatever the cwd; `glob` makes `**` span directories and keeps
 * `*` inside one name. Case is exact, as in the regular expressions.
 */
export function testPathspecs() {
  const any = (names) => names.map((n) => `:(top,glob)**/${n}`);
  // Test code: a code extension AND a test directory, `.test.` / `.spec.` in the name, or a Python / Go / Ruby test name.
  const stems = [...TEST_DIRS.map((d) => `${d}/**/*`), "*.test", "*.test.*", "*.spec", "*.spec.*"];
  return [
    ...any(CODE_EXTS.flatMap((ext) => stems.map((stem) => `${stem}.${ext}`))),
    ...any(["test_*.py", "*_test.go", "*_test.py", "*_test.rb"]),
    // TEST_CONFIG, then RUNNER_MANIFEST.
    ...any(["playwright.config.*", "jest.config.*", "vitest.config.*", "vite.config.*", "cypress.config.*", ".mocharc", ".mocharc.*"]),
    ...any(["package.json", "pyproject.toml", "pytest.ini", "setup.cfg", "tox.ini", ".github/workflows/*.yml", ".github/workflows/*.yaml"]),
    ...NOT_TEST_DIRS.map((d) => `:(top,exclude,glob)**/${d}/**`),
  ];
}

/**
 * Parse unified diff text into [{ path, line, text, ctx }] for the lines of the
 * new side: added lines, and unchanged context lines (`ctx: true`).
 */
export function diffLines(diffText) {
  const out = [];
  let path = null;
  let next = 0;
  let oldLeft = 0; // lines still owed by the current hunk; while > 0 a leading
  let newLeft = 0; // "+++ " or "--- " is content, not a file header
  for (const raw of diffText.split(/\r?\n/)) {
    const inHunk = oldLeft > 0 || newLeft > 0;
    if (!inHunk && raw.startsWith("+++ ")) {
      const p = raw.slice(4).split("\t")[0].replace(/^"|"$/g, "");
      path = p === "/dev/null" ? null : p.replace(/^b\//, "");
      continue;
    }
    if (!inHunk && (raw.startsWith("--- ") || raw.startsWith("diff --git"))) continue;
    const hunk = /^@@ -\d+(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/.exec(raw);
    if (!inHunk && hunk) {
      oldLeft = hunk[1] === undefined ? 1 : Number(hunk[1]);
      next = Number(hunk[2]);
      newLeft = hunk[3] === undefined ? 1 : Number(hunk[3]);
      continue;
    }
    if (raw.startsWith("+")) {
      if (newLeft > 0) newLeft -= 1;
      if (path !== null) out.push({ path, line: next, text: raw.slice(1), ctx: false });
      next += 1;
    } else if (raw.startsWith("-")) {
      if (oldLeft > 0) oldLeft -= 1;
    } else if (raw.startsWith(" ")) {
      if (oldLeft > 0) oldLeft -= 1;
      if (newLeft > 0) newLeft -= 1;
      if (path !== null) out.push({ path, line: next, text: raw.slice(1), ctx: true });
      next += 1;
    }
  }
  return out;
}

/** The added lines of a diff: [{ path, line, text }]. */
export function addedLines(diffText) {
  return diffLines(diffText).filter((l) => !l.ctx).map(({ path, line, text }) => ({ path, line, text }));
}

function snippet(text) {
  const t = text.trim().replace(/\s+/g, " ");
  return t.length > SNIPPET_MAX ? `${t.slice(0, SNIPPET_MAX - 1)}…` : t;
}

/** @returns {{findings: object[], waived: number, files: number}} */
export function scan(diffText) {
  const lines = diffLines(diffText).filter((l) => fileKind(l.path) !== null);
  // Context lines are looked up (a waiver already in base still covers the
  // wait under it) but never reported: only added lines are findings.
  const byKey = new Map(lines.map((l) => [`${l.path}:${l.line}`, l]));
  const added = lines.filter((l) => !l.ctx);
  const findings = [];
  let waived = 0;
  const files = new Set();

  for (const a of added) {
    const lineText = a.text.slice(0, LINE_MAX);
    const own = WAIVER.exec(lineText);
    const above = byKey.get(`${a.path}:${a.line - 1}`);
    // A waiver on the line above counts only when that line is a bare pragma
    // comment; a waiver riding on a code line covers that line alone.
    const aboveW = above ? WAIVER.exec(above.text) : null;
    const aboveBare = aboveW && above.text.replace(WAIVER, "").replace(/[#/*\-\s]/g, "") === "";
    const pragma = own || (aboveBare ? aboveW : null);
    const reason = pragma && pragma[2] ? pragma[2].trim() : "";
    const reasoned = reason.length >= MIN_REASON;

    if (own && !reasoned) {
      findings.push({ path: a.path, line: a.line, id: "waiver-no-reason", why: `waiver needs a reason of at least ${MIN_REASON} characters`, text: snippet(a.text) });
      files.add(a.path);
    }
    const probe = lineText.replace(WAIVER, "");
    let run = probe;
    for (let k = 1; k <= TIMER_JOIN_MAX && run.length < RUN_MAX; k++) {
      const nextLine = byKey.get(`${a.path}:${a.line + k}`);
      if (!nextLine || nextLine.ctx) break;
      run += `\n${nextLine.text.slice(0, LINE_MAX)}`;
    }
    const cliOnly = fileKind(a.path) === "manifest";
    const hit = PATTERNS.find((p) => (!cliOnly || p.cli) && (p.match ? p.match(probe, run) : p.re.test(probe)));
    if (!hit) continue;
    // A waiver covers a deliberate wait only; a skip or a retry is never self-approved.
    if (reasoned && hit.id === "sleep") {
      waived += 1;
      continue;
    }
    const why = pragma && hit.id !== "sleep" ? `${hit.why} (a waiver covers a deliberate wait only)` : hit.why;
    findings.push({ path: a.path, line: a.line, id: hit.id, why, text: snippet(a.text) });
    files.add(a.path);
  }
  return { findings, waived, files: files.size };
}

// Workflow-command escaping (GitHub Actions): paths come from untrusted diff text.
const escData = (v) => String(v).replace(/%/g, "%25").replace(/\r/g, "%0D").replace(/\n/g, "%0A");
const escProp = (v) => escData(v).replace(/:/g, "%3A").replace(/,/g, "%2C");

function dieUsage(msg) {
  console.error(`flaky-guard: ${msg}`);
  process.exit(2);
}

/** Ask-Contract help (scripts/README.md): the header comment above, printed as written. */
function helpText() {
  const out = [];
  for (const line of readFileSync(fileURLToPath(import.meta.url), "utf8").split("\n").slice(1)) {
    if (!line.startsWith("//")) break;
    out.push(line.replace(/^\/\/ ?/, ""));
  }
  return out.join("\n");
}

function parseArgs(argv) {
  const o = { base: process.env.GIBSON_PR_BASE || "origin/main", head: "HEAD", diff: null, format: "text", strict: false };
  const takes = new Set(["--base", "--head", "--diff", "--format"]);
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--strict") o.strict = true;
    else if (a === "--help" || a === "-h") return { help: true };
    else if (takes.has(a)) {
      if (i + 1 >= argv.length) dieUsage(`${a} requires a value`);
      const v = argv[++i];
      if (a === "--base") o.base = v;
      else if (a === "--head") o.head = v;
      else if (a === "--diff") o.diff = v;
      else o.format = v;
    } else dieUsage(`unknown flag: ${a}`);
  }
  if (!["text", "json"].includes(o.format)) dieUsage("--format must be text or json");
  // A ref is passed to git as an argument: one that starts with "-" would be read as an option.
  for (const k of ["base", "head"]) if (!o.diff && String(o[k]).startsWith("-")) dieUsage(`--${k} must be a ref, not an option: ${o[k]}`);
  return o;
}

function readDiff(o) {
  if (o.diff) {
    try {
      return readFileSync(o.diff, "utf8");
    } catch (e) {
      dieUsage(`cannot read ${o.diff}: ${e.message}`);
    }
  }
  try {
    // Plumbing-safe: user or repo diff config (external diff, textconv, relative,
    // prefixes) must not change the format this parser reads. Deleted files have
    // no added lines, so git is not asked for them. One context line carries a
    // waiver comment that already sits above an edited wait. The pathspecs keep
    // every other file out of the buffer; the GIT_*_PATHSPECS variables would
    // change what they match (literal: nothing; icase: a wider exclude).
    const env = { ...process.env };
    for (const k of ["LITERAL", "GLOB", "NOGLOB", "ICASE"]) delete env[`GIT_${k}_PATHSPECS`];
    const args = ["-c", "core.quotePath=false", "diff", "-U1", "--no-color", "--no-renames", "--no-ext-diff", "--no-textconv", "--no-relative", "--src-prefix=a/", "--dst-prefix=b/", "--diff-filter=d", "--end-of-options", `${o.base}...${o.head}`, "--", ...testPathspecs()];
    return execFileSync("git", args, {
      encoding: "utf8",
      env,
      timeout: GIT_TIMEOUT_MS,
      maxBuffer: GIT_MAX_BUFFER,
    });
  } catch (e) {
    // Fail closed: a diff too large to read whole is not scanned in part.
    if (e.code === "ENOBUFS") return dieUsage(`git diff ${o.base}...${o.head}: the diff of test files and runner config is over ${GIT_MAX_BUFFER / 1024 / 1024} MB, too large to scan`);
    return dieUsage(`git diff ${o.base}...${o.head} failed: ${String(e.message).split("\n")[0]}`);
  }
}

function main(argv) {
  const o = parseArgs(argv);
  if (o.help) return console.log(helpText());
  const { findings, waived, files } = scan(readDiff(o));
  const mode = o.strict ? "strict" : "report-only";

  if (o.format === "json") {
    console.log(JSON.stringify({ mode, findings, waived, files }, null, 2));
  } else {
    console.log(`flaky-guard: ${findings.length} finding(s) in ${files} test file(s), ${waived} waived (${mode})`);
    for (const f of findings) console.log(`  ${f.path}:${f.line} [${f.id}] ${f.why}: ${f.text}`);
    if (findings.length) {
      console.log("  Fix the root cause. If you cannot, quarantine with an issue link (playbooks/builder.md step 4a).");
      console.log("  A deliberate wait may carry: flaky-guard: allow <reason> (never a skip or a retry)");
    }
  }
  if (process.env.GITHUB_ACTIONS === "true") {
    // With --format json stdout is one JSON document; annotations go to stderr.
    const emit = o.format === "json" ? console.error : console.log;
    for (const f of findings.slice(0, MAX_ANNOTATIONS)) {
      emit(`::warning file=${escProp(f.path)},line=${f.line},title=${escProp(`flaky-guard ${f.id}`)}::${escData(f.why)}`);
    }
  }
  // Not process.exit(): stdout to a pipe is asynchronous on some hosts and a
  // large report would be cut short.
  process.exitCode = o.strict && findings.length ? 1 : 0;
}

const self = (() => { try { return realpathSync(fileURLToPath(import.meta.url)); } catch { return fileURLToPath(import.meta.url); } })();
const entry = (() => { try { return realpathSync(process.argv[1] || ""); } catch { return process.argv[1] || ""; } })();
if (self === entry) main(process.argv.slice(2));
