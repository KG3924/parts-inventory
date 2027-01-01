#!/usr/bin/env node
// Vessels V2 base CSV loader (zero external dependencies).
// Reads the delivered CSVs from a local folder, validates headers and counts,
// and writes numbered transactional SQL files (plus a psql \copy driver)
// into an output directory OUTSIDE this repository.
//
// Inputs (all 8 CSVs required by default):
//   vessels_summary.csv, dropped_entries.csv, vessel_equipment.csv,
//   dropped_equipment.csv, vessel_drawings.csv, vessel_emails.csv,
//   possible_duplicates.csv, cleanup_log.csv
// Pass --allow-missing dropped_equipment only if you intentionally omit dropped_equipment.csv.
//
// Usage:
//   node scripts/vessels-v2-load.mjs --dir /path/to/csvs --dry-run
//   node scripts/vessels-v2-load.mjs --dir /path/to/csvs --out /tmp/vessels-v2-sql --label "Vessel_equipment 2026-12-30"
//
// Run the generated files as the postgres role. On the Supabase Session pooler
// (port 5432) the user is postgres.<project-ref>.
// ANALYZE needs table ownership; run as service_role it only warns "skipping",
// and the apply can hang.
//
// No customer data is ever printed (aggregate counts only) or written inside the repo.

import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";

const __filename = fileURLToPath(import.meta.url);
const REPO_ROOT = path.resolve(path.dirname(__filename), "..");

export const FILE_SPECS = [
  {
    key: "vessels_summary",
    filename: "vessels_summary.csv",
    required: true,
    table: "stg_vessels_summary",
    columns: [
      ["vessel_id", "vessel_id"],
      ["vessel_name", "vessel_name"],
      ["level", "level"],
      ["hull_no", "hull_no"],
      ["class_type", "class/type"],
      ["builder_shipyard", "builder_shipyard"],
      ["last_contact", "last_contact"],
      ["last_contact_basis", "last_contact_basis"],
      ["confidence", "confidence"],
      ["doc_backed", "doc_backed_equipment"],
      ["first_seen", "first_seen"],
      ["documents_with_contents", "documents_with_contents"],
      ["drawing_files", "drawing_files"],
      ["email_threads", "email_threads"],
      ["raw_names", "raw_names"],
      ["aliases", "aliases"],
      ["former_names", "former_names"],
      ["merged_from_keys", "merged_from_keys"],
      ["counterpart_organization", "counterpart_organization"],
      ["contacts", "contacts"],
      ["level_note", "level_note"],
      ["shared_doc_rows", "shared_doc_rows"],
    ],
  },
  {
    key: "dropped_entries",
    filename: "dropped_entries.csv",
    required: true,
    table: "stg_dropped_entries",
    columns: [
      ["vessel_id", "vessel_id"],
      ["vessel_name", "vessel_name"],
      ["level", "level"],
      ["hull_no", "hull_no"],
      ["class_type", "class/type"],
      ["builder_shipyard", "builder_shipyard"],
      ["last_contact", "last_contact"],
      ["last_contact_basis", "last_contact_basis"],
      ["confidence", "confidence"],
      ["doc_backed", "doc_backed_equipment"],
      ["first_seen", "first_seen"],
      ["documents_with_contents", "documents_with_contents"],
      ["drawing_files", "drawing_files"],
      ["email_threads", "email_threads"],
      ["raw_names", "raw_names"],
      ["counterpart_organization", "counterpart_organization"],
      ["drop_reason", "level_note"],
      ["level_note", "level_note"],
      ["former_names", "former_names"],
      ["merged_from_keys", "merged_from_keys"],
    ],
  },
  {
    key: "vessel_equipment",
    filename: "vessel_equipment.csv",
    required: true,
    table: "stg_equipment",
    sourceFileTag: "vessel_equipment.csv",
    columns: [
      ["vessel_id", "vessel_id"],
      ["brand_manufacturer", "brand_manufacturer"],
      ["product_family", "product_family"],
      ["equipment_family", "equipment_family"],
      ["brand_confidence", "brand_confidence"],
      ["classification_signal", "classification_signal"],
      ["record_type", "record_type"],
      ["model_or_part_no", "model_or_part_no"],
      ["qty", "qty"],
      ["doc_date", "doc_date"],
      ["doc_type", "doc_type"],
      ["evidence", "evidence"],
      ["confidence", "confidence"],
      ["shared_document_vessels", "shared_document_vessels"],
      ["source_doc", "source_doc"],
      ["source", "source"],
      ["classification_basis", "classification_basis"],
      ["counterpart_organization", "counterpart_organization"],
      ["raw_vessel_string", "raw_vessel_string"],
      ["original_vessel_key", "original_vessel_key"],
    ],
  },
  {
    key: "dropped_equipment",
    filename: "dropped_equipment.csv",
    required: true,
    table: "stg_equipment",
    sourceFileTag: "dropped_equipment.csv",
    rowOffsetBase: 1000000,
    columns: [
      ["vessel_id", "vessel_id"],
      ["brand_manufacturer", "brand_manufacturer"],
      ["product_family", "product_family"],
      ["equipment_family", "equipment_family"],
      ["brand_confidence", "brand_confidence"],
      ["classification_signal", "classification_signal"],
      ["record_type", "record_type"],
      ["model_or_part_no", "model_or_part_no"],
      ["qty", "qty"],
      ["doc_date", "doc_date"],
      ["doc_type", "doc_type"],
      ["evidence", "evidence"],
      ["confidence", "confidence"],
      ["shared_document_vessels", "shared_document_vessels"],
      ["source_doc", "source_doc"],
      ["source", "source"],
      ["classification_basis", "classification_basis"],
      ["counterpart_organization", "counterpart_organization"],
      ["raw_vessel_string", "raw_vessel_string"],
      ["original_vessel_key", "original_vessel_key"],
    ],
  },
  {
    key: "drawings",
    filename: "vessel_drawings.csv",
    required: true,
    table: "stg_drawings",
    columns: [
      ["vessel_id", "vessel_id"],
      ["drawing_no", "drawing_no"],
      ["title_from_filename", "title_from_filename"],
      ["file_date", "file_date"],
      ["drawing_path", "drawing_path"],
      ["assigned", "assigned"],
    ],
  },
  {
    key: "emails",
    filename: "vessel_emails.csv",
    required: true,
    table: "stg_emails",
    columns: [
      ["vessel_id", "vessel_id"],
      ["subject", "subject"],
      ["first_date", "first_date"],
      ["last_date", "last_date"],
      ["saved_file_path", "saved_file_path"],
      ["mailbox", "mailbox"],
      ["sender_company", "counterpart_organization"],
      ["messages_in_thread", "messages_in_thread"],
    ],
  },
  {
    key: "possible_duplicates",
    filename: "possible_duplicates.csv",
    required: true,
    table: "stg_possible_duplicates",
    columns: [
      ["vessel_id_a", "vessel_id_a"],
      ["vessel_id_b", "vessel_id_b"],
      ["reason", "reason"],
      ["confidence", "confidence"],
      ["decision", "decision"],
    ],
  },
  {
    key: "cleanup_log",
    filename: "cleanup_log.csv",
    required: true,
    table: "stg_cleanup_log",
    columns: [
      ["source_id", "source_id"],
      ["target_id", "target_id"],
      ["action", "action"],
      ["source_name", "source_name"],
      ["target_name", "target_name"],
      ["reason", "reason"],
      ["records", "records"],
    ],
  },
];

export function parseCsv(text) {
  if (text.charCodeAt(0) === 0xfeff) text = text.slice(1);
  const rows = [];
  let row = [];
  let field = "";
  let inQuotes = false;
  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    if (inQuotes) {
      if (ch === '"') {
        if (text[i + 1] === '"') {
          field += '"';
          i++;
        } else {
          inQuotes = false;
        }
      } else {
        field += ch;
      }
    } else if (ch === '"') {
      inQuotes = true;
    } else if (ch === ",") {
      row.push(field);
      field = "";
    } else if (ch === "\r") {
      if (text[i + 1] === "\n") i++;
      row.push(field);
      rows.push(row);
      row = [];
      field = "";
    } else if (ch === "\n") {
      row.push(field);
      rows.push(row);
      row = [];
      field = "";
    } else {
      field += ch;
    }
  }
  if (field.length > 0 || row.length > 0) {
    row.push(field);
    rows.push(row);
  }
  if (rows.length === 0) return { headers: [], records: [] };
  const headers = rows[0];
  const records = [];
  for (let r = 1; r < rows.length; r++) {
    const vals = rows[r];
    if (vals.length === 1 && vals[0] === "") continue;
    const obj = {};
    for (let c = 0; c < headers.length; c++) {
      obj[headers[c]] = vals[c] ?? "";
    }
    records.push(obj);
  }
  return { headers, records };
}

export function contactHasPhone(raw) {
  const x = (raw || "").normalize("NFKC");
  if (/\+\s*\d/.test(x)) return true;
  if (/\(\d{2,4}\)\s*\d/.test(x)) return true;
  if (/(^|[^0-9])[0-9]{7}([^0-9]|$)/.test(x)) return true;
  if (/[0-9]{10,}/.test(x)) return true;
  if (/[0-9]{3}[^0-9A-Za-z]?[0-9]{3}[^0-9A-Za-z]?[0-9]{4}/.test(x)) return true;
  for (const m of x.matchAll(/([0-9]+(?:[ .-]+[0-9]+)+)/g)) {
    if (m[1].replace(/[^0-9]/g, "").length >= 7) return true;
  }
  return false;
}

export function sqlLit(val) {
  if (val === null || val === undefined || val === "") return "null";
  const s = String(val).replace(/\0/g, "");
  return "'" + s.replace(/'/g, "''") + "'";
}

function csvEscape(val) {
  const s = val === null || val === undefined ? "" : String(val).replace(/\0/g, "");
  if (/[",\r\n]/.test(s)) return '"' + s.replace(/"/g, '""') + '"';
  return s;
}

export function loadAndValidate(dirPath, options = {}) {
  const allowMissing = new Set(options.allowMissing || []);
  const fileHashes = {};
  const loaded = {};
  const errors = [];

  for (const spec of FILE_SPECS) {
    const full = path.join(dirPath, spec.filename);
    if (!fs.existsSync(full)) {
      if (spec.required && !allowMissing.has(spec.key) && !allowMissing.has(spec.filename)) {
        errors.push(
          spec.key === "dropped_equipment"
            ? "missing required file: dropped_equipment.csv (pass --allow-missing dropped_equipment to intentionally skip it)"
            : "missing required file: " + spec.filename
        );
      } else {
        loaded[spec.key] = [];
      }
      continue;
    }
    const buf = fs.readFileSync(full);
    fileHashes[spec.filename] = crypto.createHash("sha256").update(buf).digest("hex");
    const parsed = parseCsv(buf.toString("utf8"));
    const headerSet = new Set(parsed.headers);
    const missingCols = [];
    for (const [, csvCol] of spec.columns) {
      if (!headerSet.has(csvCol)) missingCols.push(csvCol);
    }
    if (missingCols.length > 0) {
      errors.push(spec.filename + " missing columns: " + missingCols.join(", "));
    }
    loaded[spec.key] = parsed.records;
    // psql treats a line that is exactly \. as the end of COPY data, so a
    // field holding that line would cut the \copy short. Refuse it.
    let dotLines = 0;
    for (const rec of parsed.records) {
      for (const v of Object.values(rec)) {
        if (String(v).split(/\r\n|\r|\n/).some((ln) => ln === "\\.")) dotLines++;
      }
    }
    if (dotLines > 0) {
      errors.push(spec.filename + " has " + dotLines + " field(s) containing a line that is exactly \\. ; psql \\copy would stop there. Fix the CSV before loading.");
    }
  }

  const vs = loaded.vessels_summary || [];
  const de = loaded.dropped_entries || [];
  const ve = loaded.vessel_equipment || [];
  const deq = loaded.dropped_equipment || [];
  const vd = loaded.drawings || [];
  const vm = loaded.emails || [];
  const pd = loaded.possible_duplicates || [];
  const cl = loaded.cleanup_log || [];

  const sumIds = new Set();
  let sumBlankId = 0, sumDupId = 0, sumVessel = 0, sumProgram = 0, sumClass = 0;
  let contactsTotal = 0, contactsStripped = 0;
  for (const r of vs) {
    const id = (r.vessel_id || "").trim();
    if (!id) sumBlankId++;
    else if (sumIds.has(id)) sumDupId++;
    else sumIds.add(id);
    const lv = (r.level || "").trim();
    if (lv === "vessel") sumVessel++;
    else if (lv === "program") sumProgram++;
    else if (lv === "class") sumClass++;
    for (const part of (r.contacts || "").split(/[;|]/)) {
      const p = part.trim();
      if (!p) continue;
      contactsTotal++;
      if (p.normalize("NFKC").includes("@") || contactHasPhone(p)) contactsStripped++;
    }
  }

  const dropIds = new Set();
  let dropBlankId = 0, dropDupId = 0, dropOverlap = 0, dropCust = 0, dropNonVessel = 0;
  for (const r of de) {
    const id = (r.vessel_id || "").trim();
    if (!id) dropBlankId++;
    else if (dropIds.has(id)) dropDupId++;
    else dropIds.add(id);
    if (id && sumIds.has(id)) dropOverlap++;
    const lv = (r.level || "").trim().replace(/-/g, "_");
    if (lv === "customer") dropCust++;
    else if (lv === "non_vessel") dropNonVessel++;
  }

  const allIds = new Set([...sumIds, ...dropIds]);
  let eqOrphan = 0;
  for (const r of [...ve, ...deq]) {
    if (!allIds.has((r.vessel_id || "").trim())) eqOrphan++;
  }
  let drOrphan = 0, drBlankPath = 0;
  for (const r of vd) {
    const id = (r.vessel_id || "").trim();
    if (id && !allIds.has(id)) drOrphan++;
    if (!(r.drawing_path || "").trim()) drBlankPath++;
  }
  let emOrphan = 0, emOutlook = 0, emSaved = 0;
  for (const r of vm) {
    const id = (r.vessel_id || "").trim();
    if (id && !allIds.has(id)) emOrphan++;
    if ((r.saved_file_path || "").trim()) emSaved++;
    else emOutlook++;
  }
  let pdOrphan = 0, pdSelf = 0;
  for (const r of pd) {
    const a = (r.vessel_id_a || "").trim();
    const b = (r.vessel_id_b || "").trim();
    if (!allIds.has(a) || !allIds.has(b)) pdOrphan++;
    if (a === b) pdSelf++;
  }

  if (sumBlankId) errors.push("vessels_summary blank vessel_id: " + sumBlankId);
  if (sumDupId) errors.push("vessels_summary duplicate vessel_id: " + sumDupId);
  if (dropBlankId) errors.push("dropped_entries blank vessel_id: " + dropBlankId);
  if (dropDupId) errors.push("dropped_entries duplicate vessel_id: " + dropDupId);
  if (dropOverlap) errors.push("dropped_entries overlaps vessels_summary: " + dropOverlap);
  if (eqOrphan) errors.push("equipment unknown vessel_id: " + eqOrphan);
  if (drOrphan) errors.push("drawings unknown vessel_id: " + drOrphan);
  if (drBlankPath) errors.push("drawings blank drawing_path: " + drBlankPath);
  if (emOrphan) errors.push("emails unknown vessel_id: " + emOrphan);
  if (pdOrphan) errors.push("possible_duplicates unknown vessel_id: " + pdOrphan);
  if (pdSelf) errors.push("possible_duplicates self-pair: " + pdSelf);

  const counts = {
    vessels_summary: vs.length,
    vessel: sumVessel,
    program: sumProgram,
    class: sumClass,
    dropped_entries: de.length,
    dropped_customer: dropCust,
    dropped_non_vessel: dropNonVessel,
    vessel_equipment: ve.length,
    dropped_equipment: deq.length,
    drawings: vd.length,
    emails: vm.length,
    emails_saved: emSaved,
    outlook_only_emails: emOutlook,
    possible_duplicates: pd.length,
    cleanup_log: cl.length,
    contacts_total: contactsTotal,
    contacts_stripped: contactsStripped,
  };

  return { fileHashes, counts, loaded, errors };
}

const ANALYZE_STAGING =
  "do $analyze$ declare t text; begin foreach t in array array['stg_vessels_summary','stg_dropped_entries','stg_equipment','stg_drawings','stg_emails','stg_possible_duplicates','stg_cleanup_log','stg_reference_extract','stg_v4_alias_extra','stg_v4_org_alias'] loop if to_regclass('vessels.' || t) is not null then execute format('analyze vessels.%I', t); end if; end loop; end $analyze$;";

const CONNECT_NOTE = "Connect as the postgres role. On the Supabase Session pooler (port 5432) the user is postgres.<project-ref>. ANALYZE needs table ownership; run as service_role it only warns \"skipping\", and the apply can hang.";
const CONNECT_COMMENT = "-- " + CONNECT_NOTE;
const OWNER_CHECK = "do $owner$\ndeclare bad text;\nbegin\n  select string_agg(t.name, ', ' order by t.name) into bad\n  from unnest(array['stg_vessels_summary','stg_dropped_entries','stg_equipment','stg_drawings','stg_emails','stg_possible_duplicates','stg_cleanup_log']) as t(name)\n  left join pg_catalog.pg_class c on c.oid = to_regclass('vessels.' || t.name)\n  where c.oid is null or not pg_has_role(current_user, c.relowner, 'USAGE');\n  if bad is not null then\n    raise exception 'Refusing to load: current user % does not own these vessels staging tables (or they are missing): %. Connect as the postgres role; on the Supabase Session pooler the user is postgres.<project-ref>.', current_user, bad;\n  end if;\nend $owner$;";
function STAGE_GUARD(id) {
  return [
    "do $stage_guard$",
    "declare s text; t text; n bigint; busy text := '';",
    "begin",
    "  select status into s from vessels.import_batch where id = " + sqlLit(id) + "::uuid;",
    "  if s is not null and s <> 'staged' then",
    "    raise exception 'Refusing to stage: batch % already has status %. Generate a new batch_id.', " + sqlLit(id) + ", s;",
    "  end if;",
    "  foreach t in array array['stg_vessels_summary','stg_dropped_entries','stg_equipment','stg_drawings','stg_emails','stg_possible_duplicates','stg_cleanup_log'] loop",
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
  return "If a \\copy fails, run: delete from vessels.import_batch where id = '" + id + "'::uuid and status = 'staged'; " + "The status guard stops this from wiping batch_id on an applied batch."
}

export function isInsideRepo(targetDir, repoRoot = REPO_ROOT) {
  const rel = path.relative(path.resolve(repoRoot), path.resolve(targetDir));
  return rel === "" || (!rel.startsWith("..") && !path.isAbsolute(rel));
}

export function generateSqlBundle({ dirPath, outDir, label, batchId, chunkRows = 2000, repoRoot = REPO_ROOT, allowMissing = [] }) {
  if (isInsideRepo(outDir, repoRoot)) {
    throw new Error("Refusing to write staged SQL inside the repository. Pick an output folder outside the repo, such as /tmp/vessels-v2-sql.");
  }
  const res = loadAndValidate(dirPath, { allowMissing });
  if (res.errors.length > 0) {
    throw new Error("Validation failed:\n- " + res.errors.join("\n- "));
  }

  fs.mkdirSync(outDir, { recursive: true });
  const copyDir = path.join(outDir, "copy_csv");
  fs.mkdirSync(copyDir, { recursive: true });

  const id = batchId || crypto.randomUUID();
  const batchLabel = label || ("Vessels V2 import " + new Date().toISOString().slice(0, 16));
  const filesWritten = [];

  const startSql = [
    "-- Vessels V2 step 0: create import_batch row (idempotent)",
    CONNECT_COMMENT,
    "begin;",
    "insert into vessels.import_batch (id, source_label, file_hashes, row_counts, status)",
    "values (" + sqlLit(id) + "::uuid, " + sqlLit(batchLabel) + ", " + sqlLit(JSON.stringify(res.fileHashes)) + "::jsonb, " + sqlLit(JSON.stringify(res.counts)) + "::jsonb, 'staged')",
    "on conflict (id) do nothing;",
    "commit;",
    "",
  ].join("\n");
  fs.writeFileSync(path.join(outDir, "00_batch_start.sql"), startSql, "utf8");
  filesWritten.push("00_batch_start.sql");

  const psqlCopyLines = [
    "-- Vessels V2 fast psql driver (uses \\copy from generated staging CSVs)",
    "-- STAGE ONLY: this file loads staging tables and never applies. Apply only with vessels.ves10_run_refresh (see the README Vessels refresh runbook).",
    CONNECT_COMMENT,
    "-- " + cleanupNote(id),
    "\\set ON_ERROR_STOP on",
    OWNER_CHECK,
    "\\i " + path.join(outDir, "00_batch_start.sql"),
    STAGE_GUARD(id),
    "begin;",
  ];

  let fileSeq = 1;
  for (const spec of FILE_SPECS) {
    const records = res.loaded[spec.key] || [];
    if (records.length === 0) continue;

    const dbCols = ["batch_id", "row_no"];
    if (spec.sourceFileTag) dbCols.push("source_file");
    for (const [dbCol] of spec.columns) dbCols.push(dbCol);

    const rowBase = spec.rowOffsetBase || 0;

    const copyCsvName = spec.key + ".csv";
    const copyCsvPath = path.join(copyDir, copyCsvName);
    const csvLines = [dbCols.join(",")];
    for (let i = 0; i < records.length; i++) {
      const rec = records[i];
      const vals = [id, String(rowBase + i + 1)];
      if (spec.sourceFileTag) vals.push(spec.sourceFileTag);
      for (const [, csvCol] of spec.columns) vals.push(rec[csvCol] ?? "");
      csvLines.push(vals.map(csvEscape).join(","));
    }
    fs.writeFileSync(copyCsvPath, csvLines.join("\n") + "\n", "utf8");
    psqlCopyLines.push(
      "\\copy vessels." + spec.table + " (" + dbCols.join(", ") + ") from '" + copyCsvPath.replace(/'/g, "''") + "' with (format csv, header true)"
    );

    for (let start = 0; start < records.length; start += chunkRows) {
      const slice = records.slice(start, start + chunkRows);
      const partName = String(fileSeq).padStart(2, "0") + "_stage_" + spec.key + "_" + (Math.floor(start / chunkRows) + 1) + ".sql";
      fileSeq++;
      const out = [
        "-- " + partName + " (" + slice.length + " rows into vessels." + spec.table + ")",
        "begin;",
        "insert into vessels." + spec.table + " (" + dbCols.join(", ") + ") values",
      ];
      const valueLines = [];
      for (let i = 0; i < slice.length; i++) {
        const rec = slice[i];
        const vals = [sqlLit(id) + "::uuid", String(rowBase + start + i + 1)];
        if (spec.sourceFileTag) vals.push(sqlLit(spec.sourceFileTag));
        for (const [, csvCol] of spec.columns) vals.push(sqlLit(rec[csvCol] ?? ""));
        valueLines.push("  (" + vals.join(", ") + ")");
      }
      out.push(valueLines.join(",\n"));
      out.push("on conflict (batch_id, row_no) do nothing;");
      out.push("commit;");
      out.push("");
      fs.writeFileSync(path.join(outDir, partName), out.join("\n"), "utf8");
      filesWritten.push(partName);
    }
  }

  // Stage only. The legacy ves2_apply_batch step is not generated at all: the
  // only supported way to apply a staged batch is vessels.ves10_run_refresh.
  psqlCopyLines.push("commit;");
  psqlCopyLines.push("-- Fresh staging tables have no statistics; analyze so the refresh plans well.");
  psqlCopyLines.push(ANALYZE_STAGING);
  psqlCopyLines.push("-- Batch " + id + " is staged. Next: stage V3 and V4 under this same batch_id (if refreshing them), then dry-run vessels.ves10_run_refresh.");
  psqlCopyLines.push("select " + sqlLit(id) + "::uuid as staged_batch_id, (select status from vessels.import_batch where id = " + sqlLit(id) + "::uuid) as batch_status;");
  psqlCopyLines.push("");
  fs.writeFileSync(path.join(outDir, "load_psql.sql"), psqlCopyLines.join("\n"), "utf8");

  return { batchId: id, label: batchLabel, counts: res.counts, fileHashes: res.fileHashes, filesWritten };
}

function parseArgs(argv) {
  const args = { dryRun: false, chunkRows: 2000, allowMissing: [] };
  for (let i = 2; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--dry-run") args.dryRun = true;
    else if (a === "--dir") args.dir = argv[++i];
    else if (a === "--out") args.out = argv[++i];
    else if (a === "--label") args.label = argv[++i];
    else if (a === "--batch-id") args.batchId = argv[++i];
    else if (a === "--chunk-rows") args.chunkRows = Number(argv[++i]);
    else if (a === "--allow-missing") args.allowMissing.push(argv[++i]);
    else throw new Error("Unknown argument: " + a);
  }
  return args;
}

if (process.argv[1] && path.resolve(process.argv[1]) === __filename) {
  try {
    const args = parseArgs(process.argv);
    if (!args.dir) {
      console.error("Usage: node scripts/vessels-v2-load.mjs --dir <csv-dir> [--dry-run] [--out <sql-dir>] [--label <text>] [--batch-id <uuid>] [--chunk-rows 2000] [--allow-missing dropped_equipment]");
      console.error(CONNECT_NOTE);
      process.exit(2);
    }
    if (args.dryRun || !args.out) {
      const res = loadAndValidate(args.dir, { allowMissing: args.allowMissing });
      console.log(JSON.stringify({ mode: "dry-run", ok: res.errors.length === 0, counts: res.counts, file_hashes: res.fileHashes, errors: res.errors }, null, 2));
      process.exit(res.errors.length === 0 ? 0 : 1);
    } else {
      const out = generateSqlBundle({
        dirPath: args.dir,
        outDir: args.out,
        label: args.label,
        batchId: args.batchId,
        chunkRows: args.chunkRows,
        allowMissing: args.allowMissing,
      });
      console.log(JSON.stringify({ mode: "generate", ok: true, batch_id: out.batchId, label: out.label, sql_files: out.filesWritten.length, counts: out.counts, connection: CONNECT_NOTE, if_copy_fails: cleanupNote(out.batchId) }, null, 2));
    }
  } catch (err) {
    console.error(err.message || err);
    process.exit(1);
  }
}
