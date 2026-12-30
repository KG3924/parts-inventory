#!/usr/bin/env node
// Vessels V3 reference identifier extractor (zero external dependencies).
// Reads the delivered vessel CSVs (and optional raw/files.txt and raw/qi_snapshot.jsonl)
// and writes ONLY extracted reference identifiers to <out-dir>/reference_extract.csv
// OUTSIDE this repository. Never emits raw quote text, email bodies, contacts, or
// banking details.
//
// Usage:
//   node scripts/vessels-v3-extract-refs.mjs --dir /path/to/vessels --out /tmp/vessels-v3-extract

import fs from "node:fs";
import { createHash } from "node:crypto";
import path from "node:path";
import readline from "node:readline";
import { fileURLToPath } from "node:url";
import { parseCsv, contactHasPhone, isInsideRepo } from "./vessels-v2-load.mjs";

const __filename = fileURLToPath(import.meta.url);
const REPO_ROOT = path.resolve(path.dirname(__filename), "..");

// Valid 2-digit Federal Supply Group prefixes for continuous 13-digit NSNs
const VALID_FSG = new Set([
  "10","12","13","14","15","16","17","19","20","22","23","24","25","26","28","29",
  "30","31","32","34","35","36","37","38","39","40","41","42","43","44","45","46",
  "47","48","49","51","52","53","54","55","56","58","59","60","61","62","63","65",
  "66","67","68","69","70","71","72","73","74","75","76","79","80","81","83","84",
  "85","87","88","89","91","93","95","96","99",
]);

const RE_NSN_DASH = /\b(\d{4}-\d{2}-\d{3}-\d{4})\b/g;
const RE_NSN_CONT = /\b(\d{4}0[01]\d{7})\b/g;
const RE_FFS = /\b(?:FFS(?:\s+ORDER)?(?:\s+NO\.?)?\s*[:#-]?\s*)?(A\d{6}(?:-\d{1,2})?)\b/gi;
const RE_SOL = /\b(SPE[A-Z0-9]{2,4}-?\d{2}-?[A-Z]-?[A-Z0-9]{3,6}|70Z[A-Z0-9]{2,4}-?\d{2}-?[A-Z]-?[A-Z0-9]{3,8})\b/gi;
const RE_DRAW_FILE = /\b(\d{2,4}-\d{2}[A-Z](?:-\d{1,2})?)\b/g;
const RE_QUOTE_FILE = /\b(?:Q|QT|QUOTE)[\s_-]?(\d{5,7}(?:-\d{1,2})?)\b/gi;
const RE_INV_FILE = /\b(?:INV|INVOICE)[\s_-]?(\d{5,7})\b/gi;
const RE_PO_TEXT = /\b(?:P\.?O\.?|PURCHASE\s+ORDER)\s*(?:NO\.?|#|:)?\s*([A-Z0-9][A-Z0-9-]{3,19})\b/gi;
const RE_PART_NEAR = /\b((?:IM-)?(?:SP|GA|1279|1770|2090|3020|6105|[A-Z]{2,4})[-\s]?[A-Z0-9]{2,6}(?:-[A-Z0-9]{2,6}){1,3})\b/g;

export function inferCompanyFromPath(p) {
  const s = (p || "").toLowerCase();
  if (s.includes("in-mar solutions") || s.includes("inmar logs solutions")) return "L";
  if (s.includes("in-mar systems") || s.includes("inmar logs systems")) return "S";
  return "";
}

function csvEsc(val) {
  const s = val === null || val === undefined ? "" : String(val).replace(/\0/g, "").replace(/[\r\n]+/g, " ");
  if (/[",]/.test(s)) return '"' + s.replace(/"/g, '""') + '"';
  return s;
}

function safeId(val) {
  const s = (val || "").trim();
  if (!s || s.length > 64) return "";
  if (s.normalize("NFKC").includes("@")) return "";
  return s;
}

function safePart(val) {
  const s = (val || "").trim();
  if (!s || s.length > 64) return "";
  if (s.normalize("NFKC").includes("@") || contactHasPhone(s)) return "";
  if (/^\d{4}-\d{2}-\d{3}-\d{4}$/.test(s) || /^\d{13}$/.test(s)) return "";
  return s;
}

function normAlias(raw) {
  return (raw || "")
    .toLowerCase()
    .replace(/^(m\/v|mv|t\/v|tv|s\/v|sv|r\/v|rv|uscgc|usns|uss|ss|ms|mt|sv)\s+/i, "")
    .replace(/[^a-z0-9]+/g, " ")
    .trim();
}

function buildFolderIndex(dirPath) {
  const map = new Map(); // norm -> vessel_id (or null if ambiguous)
  const add = (label, vid) => {
    const n = normAlias(label);
    if (!n || n.length < 3) return;
    if (!map.has(n)) map.set(n, vid);
    else if (map.get(n) !== vid) map.set(n, null);
  };
  for (const fn of ["vessels_summary.csv", "dropped_entries.csv"]) {
    const full = path.join(dirPath, fn);
    if (!fs.existsSync(full)) continue;
    const { records } = parseCsv(fs.readFileSync(full, "utf8"));
    for (const r of records) {
      const vid = (r.vessel_id || "").trim();
      if (!vid) continue;
      add(r.vessel_name, vid);
      for (const a of (r.aliases || "").split(/[;|]/)) add(a, vid);
      for (const a of (r.raw_names || "").split("|")) add(a, vid);
      for (const a of (r.former_names || "").split(/[;|]/)) add(a, vid);
    }
  }
  return map;
}

function matchVesselFromPath(p, folderIndex) {
  const parts = (p || "").split("/").map((x) => x.trim()).filter(Boolean);
  for (let i = parts.length - 2; i >= 0; i--) {
    const seg = parts[i];
    const vid = folderIndex.get(normAlias(seg));
    if (vid) return { vesselId: vid, vesselHint: seg.slice(0, 80) };
    // Also check "Hull NNN" token inside a folder name
    const hm = seg.match(/\bhull\s*#?\s*([a-z0-9-]+)\b/i);
    if (hm) {
      const hvid = folderIndex.get(normAlias("hull " + hm[1]));
      if (hvid) return { vesselId: hvid, vesselHint: seg.slice(0, 80) };
    }
  }
  return { vesselId: "", vesselHint: parts.length >= 2 ? parts[parts.length - 2].slice(0, 80) : "" };
}

export function extractRefsFromText({ text, pathStr, sourceKind, company, vesselId, vesselHint, sourceKey, defaultPart, emit }) {
  const s = text || "";
  const comp = company || inferCompanyFromPath(pathStr);

  for (const m of s.matchAll(RE_NSN_DASH)) {
    const nsn = m[1];
    const digits = nsn.replace(/[^0-9]/g, "");
    if (digits.length === 13) {
      let part = safePart(defaultPart);
      if (!part) {
        const win = s.slice(Math.max(0, m.index - 80), Math.min(s.length, m.index + nsn.length + 100));
        for (const pm of win.matchAll(RE_PART_NEAR)) {
          const cand = safePart(pm[1]);
          if (cand && cand.replace(/[^0-9]/g, "") !== digits) { part = cand; break; }
        }
      }
      emit({ path: pathStr, ref_type: "nsn", ref_value: nsn, company: comp, vessel_hint: vesselHint, source_kind: sourceKind, part_code: part, confidence: "high", vessel_id: vesselId, source_key: sourceKey });
    }
  }

  for (const m of s.matchAll(RE_NSN_CONT)) {
    const digits = m[1];
    if (digits.length === 13 && VALID_FSG.has(digits.slice(0, 2))) {
      let part = safePart(defaultPart);
      if (!part) {
        const win = s.slice(Math.max(0, m.index - 80), Math.min(s.length, m.index + digits.length + 100));
        for (const pm of win.matchAll(RE_PART_NEAR)) {
          const cand = safePart(pm[1]);
          if (cand && cand.replace(/[^0-9]/g, "") !== digits) { part = cand; break; }
        }
      }
      emit({ path: pathStr, ref_type: "nsn", ref_value: digits, company: comp, vessel_hint: vesselHint, source_kind: sourceKind, part_code: part, confidence: "medium", vessel_id: vesselId, source_key: sourceKey });
    }
  }

  for (const m of s.matchAll(RE_FFS)) {
    const val = safeId(m[1]);
    if (val) emit({ path: pathStr, ref_type: "ffs_order", ref_value: val.toUpperCase(), company: comp, vessel_hint: vesselHint, source_kind: sourceKind, part_code: safePart(defaultPart), confidence: "high", vessel_id: vesselId, source_key: sourceKey });
  }

  for (const m of s.matchAll(RE_SOL)) {
    const val = safeId(m[1]);
    if (val) emit({ path: pathStr, ref_type: "solicitation", ref_value: val.toUpperCase(), company: comp, vessel_hint: vesselHint, source_kind: sourceKind, part_code: safePart(defaultPart), confidence: "high", vessel_id: vesselId, source_key: sourceKey });
  }
}

export async function extractReferenceCsv({ dirPath, outDir, repoRoot = REPO_ROOT }) {
  if (isInsideRepo(outDir, repoRoot)) {
    throw new Error("Refusing to write reference_extract.csv inside the repository. Pick an output folder outside the repo, such as /tmp/vessels-v3-extract.");
  }
  fs.mkdirSync(outDir, { recursive: true });
  const outPath = path.join(outDir, "reference_extract.csv");
  const folderIndex = buildFolderIndex(dirPath);
  const seen = new Set();
  const counts = {};
  const bySource = {};
  let total = 0;

  const ws = fs.createWriteStream(outPath, { encoding: "utf8" });
  const cols = ["path","ref_type","ref_value","company","vessel_hint","source_kind","part_code","confidence","vessel_id","source_key"];
  ws.write(cols.join(",") + "\n");

  function emit(row) {
    const val = safeId(row.ref_value);
    if (!val) return;
    const key = [row.path || "", row.ref_type, val.toUpperCase(), row.company || "", row.source_kind, row.part_code || "", row.vessel_id || ""].join("|");
    if (seen.has(key)) return;
    seen.add(key);
    counts[row.ref_type] = (counts[row.ref_type] || 0) + 1;
    bySource[row.source_kind] = (bySource[row.source_kind] || 0) + 1;
    total++;
    ws.write(cols.map((c) => csvEsc(row[c] ?? "")).join(",") + "\n");
  }

  // 1. vessel_drawings.csv
  const drawFile = path.join(dirPath, "vessel_drawings.csv");
  if (fs.existsSync(drawFile)) {
    const { records } = parseCsv(fs.readFileSync(drawFile, "utf8"));
    for (const r of records) {
      const p = (r.drawing_path || "").trim();
      const vid = (r.vessel_id || "").trim();
      const comp = inferCompanyFromPath(p);
      const dno = safeId(r.drawing_no);
      if (dno) emit({ path: p, ref_type: "drawing", ref_value: dno, company: comp, vessel_hint: "", source_kind: "file_name", part_code: "", confidence: "high", vessel_id: vid, source_key: "" });
      extractRefsFromText({ text: p + " " + (r.title_from_filename || ""), pathStr: p, sourceKind: "file_name", company: comp, vesselId: vid, vesselHint: "", sourceKey: "", defaultPart: "", emit });
    }
  }

  // 2. vessel_emails.csv
  const mailFile = path.join(dirPath, "vessel_emails.csv");
  if (fs.existsSync(mailFile)) {
    const { records } = parseCsv(fs.readFileSync(mailFile, "utf8"));
    for (const r of records) {
      const p = (r.saved_file_path || "").trim();
      const vid = (r.vessel_id || "").trim();
      const subj = (r.subject || "").trim();
      const comp = inferCompanyFromPath(p);
      // Match V2's vessels.document.source_key for Outlook-only emails.
      const pgTrim = (v) => String(v ?? "").replace(/^ +| +$/g, "");
      const skey = p ? "" : "outlook:" + createHash("md5")
        .update([r.mailbox, r.last_date, r.first_date, r.subject, r.vessel_id].map(pgTrim).join("|"), "utf8")
        .digest("hex");
      extractRefsFromText({ text: subj + " " + p, pathStr: p, sourceKind: "email_subject", company: comp, vesselId: vid, vesselHint: "", sourceKey: skey, defaultPart: "", emit });
      for (const m of subj.matchAll(RE_PO_TEXT)) {
        const v = safeId(m[1]);
        if (v && /\d/.test(v)) emit({ path: p, ref_type: "customer_po", ref_value: v.toUpperCase(), company: comp, vessel_hint: "", source_kind: "email_subject", part_code: "", confidence: "medium", vessel_id: vid, source_key: skey });
      }
    }
  }

  // 3. vessel_equipment.csv + dropped_equipment.csv
  for (const fn of ["vessel_equipment.csv", "dropped_equipment.csv"]) {
    const eqFile = path.join(dirPath, fn);
    if (!fs.existsSync(eqFile)) continue;
    const { records } = parseCsv(fs.readFileSync(eqFile, "utf8"));
    for (const r of records) {
      const p = (r.source_doc || "").trim();
      const vid = (r.vessel_id || "").trim();
      const comp = inferCompanyFromPath(p);
      const part = safePart(r.model_or_part_no);
      const dt = (r.doc_type || "").trim().toLowerCase();
      if (p) {
        if (dt === "quote") {
          for (const m of p.matchAll(RE_QUOTE_FILE)) emit({ path: p, ref_type: "quote", ref_value: m[1].toUpperCase(), company: comp, vessel_hint: "", source_kind: "source_doc_path", part_code: part, confidence: "high", vessel_id: vid, source_key: "" });
        } else if (dt === "invoice") {
          for (const m of p.matchAll(RE_INV_FILE)) emit({ path: p, ref_type: "invoice", ref_value: m[1].toUpperCase(), company: comp, vessel_hint: "", source_kind: "source_doc_path", part_code: part, confidence: "high", vessel_id: vid, source_key: "" });
        }
        extractRefsFromText({ text: p + " " + (r.model_or_part_no || ""), pathStr: p, sourceKind: "source_doc_path", company: comp, vesselId: vid, vesselHint: "", sourceKey: "", defaultPart: part, emit });
      }
    }
  }

  // 4. Optional raw/files.txt (SharePoint file listing)
  const filesTxt = path.join(dirPath, "raw", "files.txt");
  if (fs.existsSync(filesTxt)) {
    const rl = readline.createInterface({ input: fs.createReadStream(filesTxt, "utf8"), crlfDelay: Infinity });
    for await (const line of rl) {
      const p = line.trim();
      if (!p) continue;
      const comp = inferCompanyFromPath(p);
      const { vesselId: fvid, vesselHint: hint } = matchVesselFromPath(p, folderIndex);
      extractRefsFromText({ text: p, pathStr: p, sourceKind: "file_name", company: comp, vesselId: fvid, vesselHint: hint, sourceKey: "", defaultPart: "", emit });
      const base = path.basename(p);
      for (const m of base.matchAll(RE_DRAW_FILE)) {
        emit({ path: p, ref_type: "drawing", ref_value: m[1].toUpperCase(), company: comp, vessel_hint: hint, source_kind: "file_name", part_code: "", confidence: "medium", vessel_id: fvid, source_key: "" });
      }
    }
  }

  // 5. Optional raw/qi_snapshot.jsonl (extracted quote/invoice text; ONLY identifiers emitted)
  const qiFile = path.join(dirPath, "raw", "qi_snapshot.jsonl");
  if (fs.existsSync(qiFile)) {
    const rl = readline.createInterface({ input: fs.createReadStream(qiFile, "utf8"), crlfDelay: Infinity });
    for await (const line of rl) {
      const trimmed = line.trim();
      if (!trimmed) continue;
      let obj;
      try { obj = JSON.parse(trimmed); } catch { continue; }
      const p = (obj.path || "").trim();
      const txt = obj.text || "";
      if (!txt) continue;
      const comp = inferCompanyFromPath(p);
      const { vesselId: qvid, vesselHint: hint } = matchVesselFromPath(p, folderIndex);
      extractRefsFromText({ text: txt, pathStr: p, sourceKind: "raw_quote", company: comp, vesselId: qvid, vesselHint: hint, sourceKey: "", defaultPart: "", emit });
    }
  }

  await new Promise((resolve, reject) => { ws.end(resolve); ws.on("error", reject); });
  return { outPath, total, counts, bySource };
}

function parseArgs(argv) {
  const args = {};
  for (let i = 2; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--dir") args.dir = argv[++i];
    else if (a === "--out") args.out = argv[++i];
    else throw new Error("Unknown argument: " + a);
  }
  return args;
}

if (process.argv[1] && path.resolve(process.argv[1]) === __filename) {
  try {
    const args = parseArgs(process.argv);
    if (!args.dir || !args.out) {
      console.error("Usage: node scripts/vessels-v3-extract-refs.mjs --dir <vessels-dir> --out <out-dir-outside-repo>");
      process.exit(2);
    }
    const res = await extractReferenceCsv({ dirPath: args.dir, outDir: args.out });
    console.log(JSON.stringify({ ok: true, out_file: res.outPath, total: res.total, counts: res.counts, by_source: res.bySource }, null, 2));
  } catch (err) {
    console.error(err.message || err);
    process.exit(1);
  }
}
