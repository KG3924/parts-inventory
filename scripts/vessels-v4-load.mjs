#!/usr/bin/env node
// Vessels V4 alias & org-alias loader (zero external dependencies).
// Validates v4_alias_extra.csv and v4_org_alias.csv and writes numbered
// transactional SQL files plus a fast psql \copy driver (load_psql.sql)
// OUTSIDE this repository.
//
// Usage:
//   node scripts/vessels-v4-load.mjs --dir /tmp/vessels-v4-extract --dry-run
//   node scripts/vessels-v4-load.mjs --dir /tmp/vessels-v4-extract --out /tmp/vessels-v4-run --label "Vessels V4 aliases and parts"
//
// Run the generated files as the postgres role (table owner). On the Supabase
// Session pooler (port 5432) the user is postgres.<project-ref>:
// postgres.<project-ref>. ANALYZE needs table ownership.

import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";
import { parseCsv, sqlLit, contactHasPhone, isInsideRepo } from "./vessels-v2-load.mjs";

const __filename = fileURLToPath(import.meta.url);
const REPO_ROOT = path.resolve(path.dirname(__filename), "..");

const VALID_ALIAS_SOURCES = new Set(["equipment", "file_name", "folder_name", "quote_reference", "curated"]);
const VALID_CONF = new Set(["high", "medium", "low"]);
const VALID_REVIEW = new Set(["approved", "needs_review", "rejected"]);
const VALID_ORG_SOURCES = new Set(["curated", "vessel_org", "customers"]);

const ALIAS_COLS = ["vessel_id", "alias", "source_kind", "source_key", "confidence", "review_state"];
const ORG_COLS = ["alias", "canonical_org", "source_kind"];

const ANALYZE_STAGING_SQL = "analyze vessels.stg_v4_alias_extra, vessels.stg_v4_org_alias;";
const OWNER_CHECK = `do $owner$
declare bad text;
begin
  select string_agg(t.name, ', ' order by t.name) into bad
  from unnest(array['stg_v4_alias_extra', 'stg_v4_org_alias']) as t(name)
  left join pg_catalog.pg_class c on c.oid = to_regclass('vessels.' || t.name)
  where c.oid is null or not pg_has_role(current_user, c.relowner, 'MEMBER');
  if bad is not null then
    raise exception 'Run V4 load as the postgres role (table owner; on Supabase Session pooler use postgres.<project-ref>). % lacks ownership of: %', current_user, bad;
  end if;
end $owner$;`;

function STAGE_GUARD(id) {
  return [
    "do $stage_guard$",
    "declare s text; t text; n bigint; busy text := '';",
    "begin",
    "  select status into s from vessels.import_batch where id = " + sqlLit(id) + "::uuid;",
    "  if s is not null and s <> 'staged' then",
    "    raise exception 'Refusing to stage: batch % already has status %. Generate a new batch_id.', " + sqlLit(id) + ", s;",
    "  end if;",
    "  foreach t in array array['stg_v4_alias_extra','stg_v4_org_alias'] loop",
    "    execute format('select count(*) from vessels.%I where batch_id = $1', t) into n using " + sqlLit(id) + "::uuid;",
    "    if n > 0 then busy := busy || t || '=' || n || ' '; end if;",
    "  end loop;",
    "  if busy <> '' then",
    "    raise exception 'Refusing to stage: batch % already has staged rows (%). Delete that staged batch and stage again.', " + sqlLit(id) + ", btrim(busy);",
    "  end if;",
    "end $stage_guard$;",
  ].join("\n");
}

function csvEscape(val) {
  const s = val === null || val === undefined ? "" : String(val).replace(/\0/g, "");
  if (/[",\r\n]/.test(s)) return '"' + s.replace(/"/g, '""') + '"';
  return s;
}

function hasBackslashDotLine(val) {
  return /(?:^|\r|\n)\\\.(?:$|\r|\n)/.test(String(val ?? ""));
}

export function loadAndValidateV4(dirPath) {
  const aliasFile = path.join(dirPath, "v4_alias_extra.csv");
  const orgFile = path.join(dirPath, "v4_org_alias.csv");
  const errors = [];
  const fileHashes = {};

  if (!fs.existsSync(aliasFile)) errors.push("Missing required file: v4_alias_extra.csv");
  if (!fs.existsSync(orgFile)) errors.push("Missing required file: v4_org_alias.csv");
  if (errors.length) return { errors, counts: {}, fileHashes, aliasRows: [], orgRows: [] };

  const aliasBuf = fs.readFileSync(aliasFile);
  const orgBuf = fs.readFileSync(orgFile);
  fileHashes["v4_alias_extra.csv"] = crypto.createHash("sha256").update(aliasBuf).digest("hex");
  fileHashes["v4_org_alias.csv"] = crypto.createHash("sha256").update(orgBuf).digest("hex");

  const aParsed = parseCsv(aliasBuf.toString("utf8"));
  const oParsed = parseCsv(orgBuf.toString("utf8"));

  for (const col of ["vessel_id", "alias", "source_kind"]) {
    if (!aParsed.headers.includes(col)) errors.push("v4_alias_extra.csv missing required column: " + col);
  }
  for (const col of ["alias", "canonical_org", "source_kind"]) {
    if (!oParsed.headers.includes(col)) errors.push("v4_org_alias.csv missing required column: " + col);
  }

  let badCopyLine = 0;
  let badAliasSource = 0, badConf = 0, badReview = 0, badAliasContact = 0, blankAlias = 0;
  const aliasRows = aParsed.records.map((r) => {
    const out = {
      vessel_id: (r.vessel_id || "").trim(),
      alias: (r.alias || "").trim(),
      source_kind: (r.source_kind || "").trim().toLowerCase(),
      source_key: (r.source_key || "").trim(),
      confidence: (r.confidence || "medium").trim().toLowerCase() || "medium",
      review_state: (r.review_state || "approved").trim().toLowerCase() || "approved",
    };
    for (const v of Object.values(out)) if (hasBackslashDotLine(v)) badCopyLine++;
    if (!out.vessel_id || !out.alias) blankAlias++;
    if (!VALID_ALIAS_SOURCES.has(out.source_kind)) badAliasSource++;
    if (!VALID_CONF.has(out.confidence)) badConf++;
    if (!VALID_REVIEW.has(out.review_state)) badReview++;
    if (out.alias.normalize("NFKC").includes("@") || contactHasPhone(out.alias)) badAliasContact++;
    return out;
  });

  let badOrgSource = 0, badOrgContact = 0, blankOrg = 0;
  const orgRows = oParsed.records.map((r) => {
    const out = {
      alias: (r.alias || "").trim(),
      canonical_org: (r.canonical_org || "").trim(),
      source_kind: (r.source_kind || "").trim().toLowerCase(),
    };
    for (const v of Object.values(out)) if (hasBackslashDotLine(v)) badCopyLine++;
    if (!out.alias || !out.canonical_org) blankOrg++;
    if (!VALID_ORG_SOURCES.has(out.source_kind)) badOrgSource++;
    if (out.alias.normalize("NFKC").includes("@") || contactHasPhone(out.alias)) badOrgContact++;
    return out;
  });

  if (badCopyLine) errors.push("v4 CSV contains a field with a line that is exactly \\.: " + badCopyLine);
  if (blankAlias) errors.push("v4_alias_extra blank vessel_id/alias: " + blankAlias);
  if (badAliasSource) errors.push("v4_alias_extra invalid source_kind: " + badAliasSource);
  if (badConf) errors.push("v4_alias_extra invalid confidence: " + badConf);
  if (badReview) errors.push("v4_alias_extra invalid review_state: " + badReview);
  if (badAliasContact) errors.push("v4_alias_extra email/phone text: " + badAliasContact);
  if (blankOrg) errors.push("v4_org_alias blank alias/canonical_org: " + blankOrg);
  if (badOrgSource) errors.push("v4_org_alias invalid source_kind: " + badOrgSource);
  if (badOrgContact) errors.push("v4_org_alias email/phone text: " + badOrgContact);

  return {
    errors,
    counts: {
      v4_alias_extra: aliasRows.length,
      v4_org_alias: orgRows.length,
    },
    fileHashes,
    aliasRows,
    orgRows,
  };
}

export function generateV4SqlBundle({ dirPath, outDir, label, batchId, chunkRows = 2000, repoRoot = REPO_ROOT }) {
  if (isInsideRepo(outDir, repoRoot)) {
    throw new Error("Refusing to write staged SQL inside the repository. Pick an output folder outside the repo, such as /tmp/vessels-v4-run.");
  }
  const res = loadAndValidateV4(dirPath);
  if (res.errors.length > 0) {
    throw new Error("Validation failed:\n- " + res.errors.join("\n- "));
  }
  const id = batchId || crypto.randomUUID();
  fs.mkdirSync(outDir, { recursive: true });
  const copyDir = path.join(outDir, "copy_csv");
  fs.mkdirSync(copyDir, { recursive: true });

  const filesWritten = [];
  const startSql = [
    "-- Vessels V4 batch start. Batch ID: " + id,
    "begin;",
    OWNER_CHECK,
    "insert into vessels.import_batch (id, source_label, file_hashes, status)",
    "values (" + sqlLit(id) + "::uuid, " + sqlLit(label || "Vessels V4 aliases and parts") + ", " + sqlLit(JSON.stringify(res.fileHashes)) + "::jsonb, 'staged')",
    "on conflict (id) do nothing;",
    "commit;",
    "",
  ].join("\n");
  fs.writeFileSync(path.join(outDir, "00_batch_start.sql"), startSql, "utf8");
  filesWritten.push("00_batch_start.sql");

  // Write copy CSVs
  const aliasCopyCsv = path.join(copyDir, "stg_v4_alias_extra.csv");
  fs.writeFileSync(
    aliasCopyCsv,
    res.aliasRows.map((r, i) => [id, i + 1, ...ALIAS_COLS.map((c) => r[c])].map(csvEscape).join(",")).join("\n") + (res.aliasRows.length ? "\n" : ""),
    "utf8"
  );
  const orgCopyCsv = path.join(copyDir, "stg_v4_org_alias.csv");
  fs.writeFileSync(
    orgCopyCsv,
    res.orgRows.map((r, i) => [id, i + 1, ...ORG_COLS.map((c) => r[c])].map(csvEscape).join(",")).join("\n") + (res.orgRows.length ? "\n" : ""),
    "utf8"
  );

  // Chunked SQL inserts
  let partNum = 1;
  function writeChunks(table, cols, rows, prefix) {
    for (let start = 0; start < rows.length; start += chunkRows) {
      const slice = rows.slice(start, start + chunkRows);
      const partName = String(partNum++).padStart(2, "0") + "_" + prefix + ".sql";
      const out = [
        "-- " + table + " rows " + (start + 1) + ".." + (start + slice.length),
        "begin;",
        "insert into vessels." + table + " (batch_id, row_no, " + cols.join(", ") + ") values",
      ];
      slice.forEach((r, idx) => {
        const vals = [sqlLit(id) + "::uuid", String(start + idx + 1), ...cols.map((c) => sqlLit(r[c]))];
        out.push("  (" + vals.join(", ") + ")" + (idx === slice.length - 1 ? "" : ","));
      });
      out.push("on conflict (batch_id, row_no) do nothing;");
      out.push("commit;");
      out.push("");
      fs.writeFileSync(path.join(outDir, partName), out.join("\n"), "utf8");
      filesWritten.push(partName);
    }
  }
  writeChunks("stg_v4_alias_extra", ALIAS_COLS, res.aliasRows, "stg_v4_alias_extra");
  writeChunks("stg_v4_org_alias", ORG_COLS, res.orgRows, "stg_v4_org_alias");

  // Stage only. The legacy ves4_apply_batch step is not generated at all: the
  // only supported way to apply a staged batch is vessels.ves10_run_refresh.

  const psqlLines = [
    "-- Fast psql driver for Vessels V4. Batch ID: " + id,
    "-- STAGE ONLY: this file loads staging tables and never applies. Apply only with vessels.ves10_run_refresh (see the README Vessels refresh runbook).",
    "-- Run as the postgres role (table owner). On the Supabase Session pooler (port 5432),",
    "-- the user is postgres.<project-ref>. ANALYZE needs table ownership.",
    "-- If a \\copy fails, clean up only this failed staged batch and start again:",
    "--   delete from vessels.import_batch where id = '" + id + "'::uuid and status = 'staged';",
    "\\set ON_ERROR_STOP on",
    OWNER_CHECK,
    "\\i " + path.join(outDir, "00_batch_start.sql"),
    STAGE_GUARD(id),
    "begin;",
    "\\copy vessels.stg_v4_alias_extra (batch_id, row_no, " + ALIAS_COLS.join(", ") + ") from '" + aliasCopyCsv + "' with (format csv)",
    "\\copy vessels.stg_v4_org_alias (batch_id, row_no, " + ORG_COLS.join(", ") + ") from '" + orgCopyCsv + "' with (format csv)",
    "commit;",
    ANALYZE_STAGING_SQL,
    "-- Batch " + id + " V4 rows are staged. Next: dry-run vessels.ves10_run_refresh with this batch_id.",
    "select " + sqlLit(id) + "::uuid as staged_batch_id, (select status from vessels.import_batch where id = " + sqlLit(id) + "::uuid) as batch_status;",
    "",
  ];
  fs.writeFileSync(path.join(outDir, "load_psql.sql"), psqlLines.join("\n"), "utf8");

  return { batchId: id, outDir, counts: res.counts, fileHashes: res.fileHashes, filesWritten };
}

function parseArgs(argv) {
  const args = { dryRun: false };
  for (let i = 2; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--dir") args.dir = argv[++i];
    else if (a === "--out") args.out = argv[++i];
    else if (a === "--label") args.label = argv[++i];
    else if (a === "--batch-id") args.batchId = argv[++i];
    else if (a === "--chunk") args.chunkRows = Number(argv[++i]);
    else if (a === "--dry-run") args.dryRun = true;
    else throw new Error("Unknown argument: " + a);
  }
  return args;
}

if (process.argv[1] && path.resolve(process.argv[1]) === __filename) {
  try {
    const args = parseArgs(process.argv);
    if (!args.dir) {
      console.error("Usage: node scripts/vessels-v4-load.mjs --dir <v4-extract-dir> [--dry-run | --out <dir-outside-repo> --label <text>]");
      process.exit(2);
    }
    if (args.dryRun) {
      const r = loadAndValidateV4(args.dir);
      console.log(JSON.stringify({ ok: r.errors.length === 0, counts: r.counts, file_hashes: r.fileHashes, errors: r.errors }, null, 2));
      process.exit(r.errors.length === 0 ? 0 : 1);
    } else {
      if (!args.out) {
        console.error("Pass --out <dir-outside-repo> or --dry-run");
        process.exit(2);
      }
      const out = generateV4SqlBundle({ dirPath: args.dir, outDir: args.out, label: args.label, batchId: args.batchId, chunkRows: args.chunkRows });
      console.log(JSON.stringify({ ok: true, batch_id: out.batchId, out_dir: out.outDir, files: out.filesWritten.length, counts: out.counts }, null, 2));
    }
  } catch (err) {
    console.error(err.message || err);
    process.exit(1);
  }
}
