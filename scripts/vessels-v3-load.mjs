#!/usr/bin/env node
// Vessels V3 reference extract loader (zero external dependencies).
// Validates reference_extract.csv and writes numbered transactional SQL files
// plus a fast psql \copy driver (load_psql.sql) OUTSIDE this repository.
//
// Usage:
//   node scripts/vessels-v3-load.mjs --file /tmp/vessels-v3-extract/reference_extract.csv --dry-run
//   node scripts/vessels-v3-load.mjs --file /tmp/vessels-v3-extract/reference_extract.csv --out /tmp/vessels-v3-run --label "Vessels V3 reference extract"
//
// Run the generated files as the postgres role. On the Supabase Session pooler
// (port 5432) the user is postgres.<project-ref>.
// ANALYZE needs table ownership; run as service_role it only warns "skipping".

import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";
import { parseCsv, sqlLit, contactHasPhone, isInsideRepo } from "./vessels-v2-load.mjs";

const __filename = fileURLToPath(import.meta.url);
const REPO_ROOT = path.resolve(path.dirname(__filename), "..");

const VALID_TYPES = new Set([
  "quote","invoice","customer_po","ffs_order","vendor_order",
  "project","hull","drawing","nsn","niin","solicitation","serial","other",
]);
const VALID_SOURCES = new Set([
  "source_doc_path","email_subject","file_name","archive_po","folder_path","app",
  "archive_serial","archive_drawing","raw_quote","nsn_crossref",
]);
const COLUMNS = [
  "path","ref_type","ref_value","company","vessel_hint","source_kind","part_code","confidence","vessel_id","source_key",
];

const CONNECT_NOTE = "Connect as the postgres role. On the Supabase Session pooler (port 5432) the user is postgres.<project-ref>. ANALYZE needs table ownership; run as service_role it only warns \"skipping\", and the apply can hang.";
const ANALYZE_STG = "analyze vessels.stg_reference_extract;";
const OWNER_CHECK = [
  "do $owner$",
  "declare ok boolean;",
  "begin",
  "  select c.oid is not null and pg_has_role(current_user, c.relowner, 'USAGE') into ok",
  "  from pg_catalog.pg_class c where c.oid = to_regclass('vessels.stg_reference_extract');",
  "  if not coalesce(ok, false) then",
  "    raise exception 'Refusing to load: current user % does not own vessels.stg_reference_extract (or it is missing). Connect as the postgres role; on the Supabase Session pooler the user is postgres.<project-ref>.', current_user;",
  "  end if;",
  "end $owner$;",
].join("\n");

function STAGE_GUARD(id) {
  return [
    "do $stage_guard$",
    "declare s text; t text; n bigint; busy text := '';",
    "begin",
    "  select status into s from vessels.import_batch where id = " + sqlLit(id) + "::uuid;",
    "  if s is not null and s <> 'staged' then",
    "    raise exception 'Refusing to stage: batch % already has status %. Generate a new batch_id.', " + sqlLit(id) + ", s;",
    "  end if;",
    "  foreach t in array array['stg_reference_extract'] loop",
    "    execute format('select count(*) from vessels.%I where batch_id = $1', t) into n using " + sqlLit(id) + "::uuid;",
    "    if n > 0 then busy := busy || t || '=' || n || ' '; end if;",
    "  end loop;",
    "  if busy <> '' then",
    "    raise exception 'Refusing to stage: batch % already has staged rows (%). Delete that staged batch and stage again.', " + sqlLit(id) + ", btrim(busy);",
    "  end if;",
    "end $stage_guard$;",
  ].join("\n");
}

function cleanupNote(id) {
  return "If a \\copy fails, run: delete from vessels.import_batch where id = '" + id + "'::uuid and status = 'staged'; The status guard stops this from wiping batch_id on an applied batch.";
}

function csvEscape(val) {
  const s = val === null || val === undefined ? "" : String(val).replace(/\0/g, "");
  if (/[",\r\n]/.test(s)) return '"' + s.replace(/"/g, '""') + '"';
  return s;
}

export function loadAndValidateRefs(filePath) {
  const errors = [];
  if (!fs.existsSync(filePath)) {
    return { fileHash: "", counts: {}, records: [], errors: ["missing reference_extract.csv: " + filePath] };
  }
  const buf = fs.readFileSync(filePath);
  const fileHash = crypto.createHash("sha256").update(buf).digest("hex");
  const parsed = parseCsv(buf.toString("utf8"));
  const headerSet = new Set(parsed.headers);
  for (const req of ["path","ref_type","ref_value","company","vessel_hint","source_kind"]) {
    if (!headerSet.has(req)) errors.push("reference_extract.csv missing column: " + req);
  }

  let badType = 0, badSource = 0, badCompany = 0, badNsn = 0, badNiin = 0, badContact = 0, dotLines = 0;
  const counts = { reference_extract: parsed.records.length, nsn: 0, niin: 0, solicitation: 0, ffs_order: 0, drawing: 0, quote: 0, invoice: 0, customer_po: 0, serial: 0 };

  for (const r of parsed.records) {
    for (const v of Object.values(r)) {
      if (String(v).split(/\r\n|\r|\n/).some((ln) => ln === "\\.")) dotLines++;
    }
    const rt = (r.ref_type || "").trim().toLowerCase();
    const sk = (r.source_kind || "").trim().toLowerCase();
    const co = (r.company || "").trim().toUpperCase();
    const rv = (r.ref_value || "").trim();
    const pc = (r.part_code || "").trim();
    if (!VALID_TYPES.has(rt)) badType++;
    else if (rt in counts) counts[rt]++;
    if (!VALID_SOURCES.has(sk)) badSource++;
    if (co && co !== "L" && co !== "S") badCompany++;
    if (rt === "nsn" && rv.replace(/[^0-9]/g, "").length !== 13) badNsn++;
    if (rt === "niin" && rv.replace(/[^0-9]/g, "").length !== 9 && rv.replace(/[^0-9]/g, "").length !== 13) badNiin++;
    if (rv.normalize("NFKC").includes("@") || pc.normalize("NFKC").includes("@") || contactHasPhone(pc)) badContact++;
  }

  if (dotLines > 0) errors.push("reference_extract.csv has " + dotLines + " field(s) containing a line that is exactly \\. ; psql \\copy would stop there. Fix the CSV before loading.");
  if (badType > 0) errors.push("invalid ref_type: " + badType);
  if (badSource > 0) errors.push("invalid source_kind: " + badSource);
  if (badCompany > 0) errors.push("invalid company: " + badCompany);
  if (badNsn > 0) errors.push("invalid NSN (must be 13 digits): " + badNsn);
  if (badNiin > 0) errors.push("invalid NIIN (must be 9 digits): " + badNiin);
  if (badContact > 0) errors.push("email or phone-like text in ref_value/part_code: " + badContact);

  return { fileHash, counts, records: parsed.records, errors };
}

export function generateRefSqlBundle({ filePath, outDir, label, batchId, chunkRows = 2000, repoRoot = REPO_ROOT }) {
  if (isInsideRepo(outDir, repoRoot)) {
    throw new Error("Refusing to write staged SQL inside the repository. Pick an output folder outside the repo, such as /tmp/vessels-v3-run.");
  }
  const res = loadAndValidateRefs(filePath);
  if (res.errors.length > 0) throw new Error("Validation failed:\n- " + res.errors.join("\n- "));

  fs.mkdirSync(outDir, { recursive: true });
  const copyDir = path.join(outDir, "copy_csv");
  fs.mkdirSync(copyDir, { recursive: true });

  const id = batchId || crypto.randomUUID();
  const batchLabel = label || ("Vessels V3 reference extract " + new Date().toISOString().slice(0, 16));
  const filesWritten = [];

  const startSql = [
    "-- Vessels V3 step 0: create import_batch row (idempotent)",
    "-- " + CONNECT_NOTE,
    "begin;",
    "insert into vessels.import_batch (id, source_label, file_hashes, row_counts, status)",
    "values (" + sqlLit(id) + "::uuid, " + sqlLit(batchLabel) + ", " + sqlLit(JSON.stringify({ "reference_extract.csv": res.fileHash })) + "::jsonb, " + sqlLit(JSON.stringify(res.counts)) + "::jsonb, 'staged')",
    "on conflict (id) do nothing;",
    "commit;",
    "",
  ].join("\n");
  fs.writeFileSync(path.join(outDir, "00_batch_start.sql"), startSql, "utf8");
  filesWritten.push("00_batch_start.sql");

  const dbCols = ["batch_id", "row_no", ...COLUMNS];
  const copyCsvPath = path.join(copyDir, "reference_extract.csv");
  const csvLines = [dbCols.join(",")];
  for (let i = 0; i < res.records.length; i++) {
    const rec = res.records[i];
    const vals = [id, String(i + 1), ...COLUMNS.map((c) => rec[c] ?? "")];
    csvLines.push(vals.map(csvEscape).join(","));
  }
  fs.writeFileSync(copyCsvPath, csvLines.join("\n") + "\n", "utf8");

  let fileSeq = 1;
  for (let start = 0; start < res.records.length; start += chunkRows) {
    const slice = res.records.slice(start, start + chunkRows);
    const partName = String(fileSeq).padStart(2, "0") + "_stage_refs_" + (Math.floor(start / chunkRows) + 1) + ".sql";
    fileSeq++;
    const out = [
      "-- " + partName + " (" + slice.length + " rows into vessels.stg_reference_extract)",
      "begin;",
      "insert into vessels.stg_reference_extract (" + dbCols.join(", ") + ") values",
    ];
    const valueLines = [];
    for (let i = 0; i < slice.length; i++) {
      const rec = slice[i];
      const vals = [sqlLit(id) + "::uuid", String(start + i + 1), ...COLUMNS.map((c) => sqlLit(rec[c] ?? ""))];
      valueLines.push("  (" + vals.join(", ") + ")");
    }
    out.push(valueLines.join(",\n"));
    out.push("on conflict (batch_id, row_no) do nothing;");
    out.push("commit;");
    out.push("");
    fs.writeFileSync(path.join(outDir, partName), out.join("\n"), "utf8");
    filesWritten.push(partName);
  }

  // Stage only. The legacy ves3_apply_ref_batch step is not generated at all: the
  // only supported way to apply a staged batch is vessels.ves10_run_refresh.

  const psqlLines = [
    "-- Vessels V3 fast psql driver (uses \\copy from generated staging CSV)",
    "-- STAGE ONLY: this file loads staging tables and never applies. Apply only with vessels.ves10_run_refresh (see the README Vessels refresh runbook).",
    "-- " + CONNECT_NOTE,
    "-- " + cleanupNote(id),
    "\\set ON_ERROR_STOP on",
    OWNER_CHECK,
    "\\i " + path.join(outDir, "00_batch_start.sql"),
    STAGE_GUARD(id),
    "begin;",
    "\\copy vessels.stg_reference_extract (" + dbCols.join(", ") + ") from '" + copyCsvPath.replace(/'/g, "''") + "' with (format csv, header true)",
    "commit;",
    ANALYZE_STG,
    "-- Batch " + id + " V3 rows are staged. Next: dry-run vessels.ves10_run_refresh with this batch_id.",
    "select " + sqlLit(id) + "::uuid as staged_batch_id, (select status from vessels.import_batch where id = " + sqlLit(id) + "::uuid) as batch_status;",
    "",
  ];
  fs.writeFileSync(path.join(outDir, "load_psql.sql"), psqlLines.join("\n"), "utf8");

  return { batchId: id, label: batchLabel, counts: res.counts, fileHash: res.fileHash, filesWritten };
}

function parseArgs(argv) {
  const args = { dryRun: false, chunkRows: 2000 };
  for (let i = 2; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--dry-run") args.dryRun = true;
    else if (a === "--file") args.file = argv[++i];
    else if (a === "--dir") args.file = path.join(argv[++i], "reference_extract.csv");
    else if (a === "--out") args.out = argv[++i];
    else if (a === "--label") args.label = argv[++i];
    else if (a === "--batch-id") args.batchId = argv[++i];
    else if (a === "--chunk-rows") args.chunkRows = Number(argv[++i]);
    else throw new Error("Unknown argument: " + a);
  }
  return args;
}

if (process.argv[1] && path.resolve(process.argv[1]) === __filename) {
  try {
    const args = parseArgs(process.argv);
    if (!args.file) {
      console.error("Usage: node scripts/vessels-v3-load.mjs --file <reference_extract.csv> [--dry-run] [--out <sql-dir>] [--label <text>] [--batch-id <uuid>]");
      console.error(CONNECT_NOTE);
      process.exit(2);
    }
    if (args.dryRun || !args.out) {
      const res = loadAndValidateRefs(args.file);
      console.log(JSON.stringify({ mode: "dry-run", ok: res.errors.length === 0, counts: res.counts, file_hash: res.fileHash, errors: res.errors }, null, 2));
      process.exit(res.errors.length === 0 ? 0 : 1);
    } else {
      const out = generateRefSqlBundle({ filePath: args.file, outDir: args.out, label: args.label, batchId: args.batchId, chunkRows: args.chunkRows });
      console.log(JSON.stringify({ mode: "generate", ok: true, batch_id: out.batchId, label: out.label, sql_files: out.filesWritten.length, counts: out.counts, connection: CONNECT_NOTE, if_copy_fails: cleanupNote(out.batchId) }, null, 2));
    }
  } catch (err) {
    console.error(err.message || err);
    process.exit(1);
  }
}
