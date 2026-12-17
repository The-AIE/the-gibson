#!/usr/bin/env node
/**
 * review-findings-lint.mjs — lint the Findings section of a review body (#401)
 *
 * WHAT IT DOES
 *   Parses a review body and reports: a finding missing a field its kind
 *   requires (a blocking kind needs `trigger:`; a `pre-existing` finding needs
 *   `trigger:` and `base:` evidence that names a path:line or a commit SHA,
 *   #758), a finding without `class:`, an unknown class, an unknown kind, and
 *   a missing or non-final VERDICT line. Vocabularies, including the
 *   requirable field list and its report wording, come from
 *   config/review-finding-classes.v1.json. A malformed vocabulary (missing
 *   `fields`, `kinds` or `classes`, a `defaultKind` that is not a known
 *   lowercase kind, a non-lowercase kind or class key, a bad `requires` list,
 *   a non-boolean `blocking`, a blocking kind that does not require `trigger`)
 *   is a config error: `lint()` throws it, and the CLI exits 2. Checked once.
 *   The linter checks required lines and the `base:` shape. It cannot check
 *   that a `pre-existing` defect is unreached by the diff; that stays
 *   reviewer judgment. A reached defect stays a blocker.
 *
 * WHY
 *   A finding with no reachable trigger is speculation, and a finding with no
 *   class cannot be counted per class. Both are checkable by machine.
 *
 * RISKS
 *   - Report-only. Not wired into any merge gate by #401.
 *   - Heuristic markdown parse: findings are top-level `- ` bullets under the
 *     `### Findings` heading. Field lines are lowercase names from `fields`,
 *     plain or as nested bullets (`  - base: ...`). The first non-empty value
 *     for each name is kept, so a later prose sub-bullet does not replace it.
 *   - `path:line` is matched by shape. An extensionless path counts when it
 *     has a slash or starts with a capital letter (`LICENSE:12`); write a
 *     lowercase one as `./name:line`.
 *
 * USAGE
 *   node scripts/review-findings-lint.mjs --file review.md
 *   gh pr view N --json body -q .body | node scripts/review-findings-lint.mjs
 *   node scripts/review-findings-lint.mjs --help
 *
 * EXIT CODES
 *   0 clean   1 lint findings reported   2 usage or unreadable input/config
 */

import { readFileSync, realpathSync } from "node:fs";
import { parseFlags } from "./lib/args.mjs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const HERE = dirname(fileURLToPath(import.meta.url));
const DEFAULT_CLASSES = resolve(HERE, "../config/review-finding-classes.v1.json");
const VERDICT_RE = /^VERDICT:\s*(APPROVE|REQUEST_CHANGES)\s*$/;
const LOWER_NAME_RE = /^[a-z][a-z0-9-]*$/;
// path:line. The path has a dot or a slash (`a.ts:10`, `docs/LICENSE:4`,
// `./justfile:3`), or is an extensionless name that starts with a capital
// letter (`LICENSE:12`, `Dockerfile:10`). A lowercase bare word (`word:12`,
// `line:12`), a clock time (`10:30`) and a host:port stay prose, so write a
// lowercase extensionless file as `./name:line`. `n/a` has no line number.
const PATH_LINE_RE =
  /(?:^|[\s`'"(])(?:[A-Za-z0-9_@+-]*[./][A-Za-z0-9_./@+-]*|[A-Z][A-Za-z0-9_@+-]*):[0-9]+\b/;
const SHA_RE = /\b[0-9a-f]{7,40}\b/gi;

function help() {
  console.log(`review-findings-lint.mjs — lint reviewer findings (#401)

WHAT IT DOES
  Checks each finding under "### Findings": a finding carries every field its
  kind requires (blocker: trigger; pre-existing: trigger and base evidence
  with a path:line or a commit SHA), every finding has a known class and an
  explicit known kind, VERDICT is the last line. A malformed vocabulary file
  is a config error (exit 2).

WHY
  Findings with no trigger are speculation; findings with no class cannot be
  measured per class.

RISKS
  Report-only; not a merge gate. Heuristic markdown parse.

USAGE
  node scripts/review-findings-lint.mjs --file review.md [--classes path]
  <body> | node scripts/review-findings-lint.mjs

EXAMPLES
  node scripts/review-findings-lint.mjs --file review.md; echo $?
  # 0 = clean, 1 = findings reported, 2 = usage / unreadable input or config
`);
}

function compileFieldRe(fieldNames) {
  const names = ["kind", "class", ...fieldNames].map((name) =>
    name.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"),
  );
  // Lowercase names only. `  - Trigger:` is prose, not a field line.
  return new RegExp(`^\\s*(?:[-*]\\s+)?(${names.join("|")}):\\s*(.*?)\\s*$`);
}

// The first non-empty value wins. A later sub-bullet does not replace it,
// and an empty line does not block a later real value. Own keys only: a field
// may be named `constructor`, which every plain object inherits.
function assignField(fields, name, value) {
  if (Object.hasOwn(fields, name) && fields[name]) return;
  fields[name] = value;
}

export function parseFindings(body, fieldNames) {
  const fieldRe = compileFieldRe(fieldNames);
  const lines = body.split(/\r?\n/);
  const start = lines.findIndex((l) => /^#{2,4}\s+Findings\s*$/i.test(l));
  if (start === -1) return [];
  const items = [];
  let cur = null;
  for (let i = start + 1; i < lines.length; i++) {
    const line = lines[i];
    if (/^#{1,4}\s/.test(line) || VERDICT_RE.test(line.trim())) break;
    if (/^[-*]\s+/.test(line)) {
      // No prototype: an absent field reads as absent, whatever its name.
      const fields = Object.create(null);
      cur = { line: i + 1, text: line.replace(/^[-*]\s+/, "").trim(), fields };
      items.push(cur);
      const inline = fieldRe.exec(cur.text);
      if (inline) assignField(cur.fields, inline[1], inline[2]);
    } else if (cur && line.trim()) {
      const f = fieldRe.exec(line);
      if (f) assignField(cur.fields, f[1], f[2]);
    }
  }
  return items.filter((it) => !/^(none|no findings)\.?$/i.test(it.text));
}

// A commit token is 7–40 hex digits and contains a–f, or a full 40-digit
// object name. An all-digit issue number does not count. `n/a` and `-` do not.
export function baseEvidenceHasLocator(value) {
  if (PATH_LINE_RE.test(value)) return true;
  SHA_RE.lastIndex = 0;
  let match;
  while ((match = SHA_RE.exec(value))) {
    if (match[0].length === 40 || /[a-f]/i.test(match[0])) return true;
  }
  return false;
}

// Errors in the vocabulary file itself, independent of any review body.
const isRecord = (v) => v !== null && typeof v === "object" && !Array.isArray(v);

export function validateVocab(vocab) {
  if (!isRecord(vocab)) return ["the vocabulary is not an object"];
  const errors = [];
  if (!isRecord(vocab.classes)) errors.push("the vocabulary has no classes object");
  else {
    for (const name of Object.keys(vocab.classes)) {
      if (!LOWER_NAME_RE.test(name)) errors.push(`class key '${name}' is not lowercase`);
    }
  }
  const fields = isRecord(vocab.fields) ? vocab.fields : null;
  if (!fields) errors.push("the vocabulary has no fields object");
  else {
    for (const [name, spec] of Object.entries(fields)) {
      if (!LOWER_NAME_RE.test(name) || name === "kind" || name === "class") {
        errors.push(`field key '${name}' is not a lowercase requirable name`);
        continue;
      }
      if (!isRecord(spec) || typeof spec.missing !== "string" || spec.missing.trim() === "") {
        errors.push(`field '${name}' needs a missing-report string`);
        continue;
      }
      if (spec.evidence !== undefined && spec.evidence !== "path-line-or-sha") {
        errors.push(`field '${name}' has an unknown evidence rule`);
      }
    }
  }
  if (!isRecord(vocab.kinds)) {
    errors.push("the vocabulary has no kinds object");
    return errors;
  }
  if (typeof vocab.defaultKind !== "string" || !Object.hasOwn(vocab.kinds, vocab.defaultKind)) {
    errors.push("defaultKind is not a known kind in the vocabulary");
  } else if (!LOWER_NAME_RE.test(vocab.defaultKind)) {
    errors.push(`defaultKind '${vocab.defaultKind}' is not lowercase`);
  }
  for (const [name, def] of Object.entries(vocab.kinds)) {
    if (!LOWER_NAME_RE.test(name)) errors.push(`kind key '${name}' is not lowercase`);
    if (!isRecord(def)) {
      errors.push(`kind '${name}' is not an object in the vocabulary`);
      continue;
    }
    if (typeof def.blocking !== "boolean") {
      errors.push(`kind '${name}' blocking is not a boolean`);
    }
    const requires = def.requires;
    if (requires !== undefined && !Array.isArray(requires)) {
      errors.push(`kind '${name}' has an invalid requires list in the vocabulary`);
      continue;
    }
    const seen = new Set();
    for (const field of requires ?? []) {
      if (typeof field !== "string") {
        errors.push(`kind '${name}' requires a non-string field`);
        continue;
      }
      if (seen.has(field)) {
        errors.push(`kind '${name}' lists required field '${field}' more than once`);
        continue;
      }
      seen.add(field);
      if (!fields || !Object.hasOwn(fields, field)) {
        errors.push(`kind '${name}' requires unknown field '${field}'`);
      }
    }
    // The one place the blocking-needs-a-trigger invariant lives: a vocabulary
    // edit cannot drop it without failing here. Only a boolean true counts.
    if (def.blocking === true && !(requires ?? []).includes("trigger")) {
      errors.push(`blocking kind '${name}' does not require 'trigger'`);
    }
  }
  return errors;
}

// Throws on a malformed vocabulary, so a caller that imports lint() directly
// cannot get a clean result from a requirement the vocabulary failed to state.
// This is the only validation call. The CLI catches it and exits 2.
export function lint(body, vocab) {
  const vocabErrors = validateVocab(vocab);
  if (vocabErrors.length > 0) {
    throw new Error(`invalid review-finding vocabulary: ${vocabErrors.join("; ")}`);
  }
  const problems = [];
  const kinds = vocab.kinds;
  const classes = vocab.classes;
  const fields = vocab.fields;
  for (const it of parseFindings(body, Object.keys(fields))) {
    const kind = (it.fields.kind || vocab.defaultKind).toLowerCase();
    if (!it.fields.kind) problems.push(`line ${it.line}: finding without kind`);
    const cls = (it.fields.class || "").toLowerCase();
    const where = `line ${it.line}`;
    // Own keys only: `constructor` or `toString` is not a kind or a class.
    const def = Object.hasOwn(kinds, kind) ? kinds[kind] : undefined;
    if (!def) problems.push(`${where}: unknown kind '${kind}'`);
    if (!cls) problems.push(`${where}: finding without class`);
    else if (!Object.hasOwn(classes, cls)) problems.push(`${where}: unknown class '${cls}'`);
    // Required fields come from the kind's `requires` list and nowhere else.
    const required = def?.requires ?? [];
    for (const field of required) {
      const spec = fields[field];
      const value = Object.hasOwn(it.fields, field) ? it.fields[field] : "";
      if (!value.length) {
        const subject = def.blocking === true && field === "trigger" ? "blocking" : kind;
        problems.push(`${where}: ${subject} finding without ${spec.missing}`);
        continue;
      }
      if (spec.evidence === "path-line-or-sha" && !baseEvidenceHasLocator(value)) {
        problems.push(`${where}: ${kind} finding ${spec.missing} is not a path:line or commit SHA`);
      }
    }
  }
  const nonEmpty = body.split(/\r?\n/).map((l) => l.trim()).filter(Boolean);
  const last = nonEmpty[nonEmpty.length - 1] || "";
  if (!VERDICT_RE.test(last)) {
    problems.push(nonEmpty.some((l) => VERDICT_RE.test(l))
      ? "VERDICT line is not the final line"
      : "missing VERDICT line");
  }
  return problems;
}

function main() {
  const args = process.argv.slice(2);
  if (args.includes("-h") || args.includes("--help")) return help();
  const opt = parseFlags(args, {
    flags: {
      "--file": { key: "file", default: null },
      "--classes": { key: "classes", default: DEFAULT_CLASSES },
    },
  });
  const file = opt.file;
  const classesPath = opt.classes;
  let vocab;
  let body;
  try {
    vocab = JSON.parse(readFileSync(classesPath, "utf8"));
    body = readFileSync(file ?? 0, "utf8");
  } catch (err) {
    console.error(`review-findings-lint: ${err.message}`);
    process.exit(2);
  }
  let problems;
  try {
    problems = lint(body, vocab);
  } catch (err) {
    if (err instanceof Error && err.message.startsWith("invalid review-finding vocabulary:")) {
      console.error(`review-findings-lint: ${classesPath}: ${err.message}`);
      process.exit(2);
    }
    throw err;
  }
  if (problems.length === 0) {
    console.log("review-findings-lint: clean");
    return;
  }
  for (const p of problems) console.log(`review-findings-lint: ${p}`);
  process.exit(1);
}

function isEntry() {
  try {
    return realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url));
  } catch {
    return false;
  }
}

if (process.argv[1] && isEntry()) main();
