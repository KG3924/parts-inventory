#!/usr/bin/env node
// Vessels V4 derived-alias and organization-alias extractor (zero dependencies).
// Reads the delivered vessel CSVs (and optional raw/files.txt) and writes
// ONLY clean derived aliases and legal-suffix-stripped organization aliases to:
//   <out-dir>/v4_alias_extra.csv
//   <out-dir>/v4_org_alias.csv
// OUTSIDE this repository. Never emits raw file contents, emails, or phone text.
//
// Usage:
//   node scripts/vessels-v4-extract.mjs --dir /path/to/vessels --out /tmp/vessels-v4-extract

import fs from "node:fs";
import path from "node:path";
import readline from "node:readline";
import { createHash } from "node:crypto";
import { fileURLToPath } from "node:url";
import { parseCsv, contactHasPhone, isInsideRepo } from "./vessels-v2-load.mjs";

const __filename = fileURLToPath(import.meta.url);
const REPO_ROOT = path.resolve(path.dirname(__filename), "..");

const LEGAL_SUFFIX_RE = /(?:,?\s+(?:l\.?l\.?c\.?|inc\.?|incorporated|corp\.?|corporation|ltd\.?|limited|co\.?|company|l\.?p\.?|l\.?l\.?p\.?|p\.?c\.?|p\.?l\.?l\.?c\.?|gmbh|s\.?a\.?|a\.?s\.?|b\.?v\.?|n\.?v\.?))+\s*$/i;

function csvEsc(val) {
  const s = val === null || val === undefined ? "" : String(val).replace(/\0/g, "").replace(/[\r\n]+/g, " ");
  if (/[",]/.test(s)) return '"' + s.replace(/"/g, '""') + '"';
  return s;
}

function normAlias(raw) {
  return String(raw || "")
    .toLowerCase()
    .replace(/^(m\/v|mv|t\/v|tv|s\/v|sv|r\/v|rv|uscgc|usns|uss|ss|ms|mt)\s+/i, "")
    .replace(/[^a-z0-9]+/g, " ")
    .trim();
}

function normOrg(raw) {
  return String(raw || "").toLowerCase().replace(/[^a-z0-9]+/g, " ").trim();
}

function isCleanText(raw, maxLen = 120) {
  const s = String(raw || "").trim();
  if (s.length < 2 || s.length > maxLen) return false;
  if (s.normalize("NFKC").includes("@")) return false;
  if (contactHasPhone(s)) return false;
  return true;
}

// Builder token normalization so "W&D" matches "Washburn & Doughty", etc.
function builderTokens(raw) {
  const s = String(raw || "").toLowerCase();
  const toks = new Set();
  if (/washburn|w\s*&\s*d\b/.test(s)) toks.add("washburn_doughty");
  if (/eastern\s+ship/.test(s) || /^eastern\b/.test(s.trim())) toks.add("eastern");
  if (/horizon\s+ship/.test(s) || /^horizon\b/.test(s.trim())) toks.add("horizon");
  if (/bollinger/.test(s)) toks.add("bollinger");
  if (/halter|vt\s*halter/.test(s)) toks.add("halter");
  if (/master\s+boat/.test(s)) toks.add("master_boat");
  if (/steiner/.test(s)) toks.add("steiner");
  if (/conrad/.test(s)) toks.add("conrad");
  if (/dakota\s+creek/.test(s)) toks.add("dakota_creek");
  if (/nichols/.test(s)) toks.add("nichols");
  if (/vigor/.test(s)) toks.add("vigor");
  if (/gulf\s+island/.test(s)) toks.add("gulf_island");
  if (/senesco/.test(s)) toks.add("senesco");
  if (/gladding/.test(s)) toks.add("gladding_hearn");
  if (/derecktor/.test(s)) toks.add("derecktor");
  if (/austal/.test(s)) toks.add("austal");
  if (/marinette/.test(s)) toks.add("marinette");
  if (/ingalls/.test(s)) toks.add("ingalls");
  if (/nassco/.test(s)) toks.add("nassco");
  if (/biw|bath\s+iron/.test(s)) toks.add("biw");
  if (/metal\s+shark/.test(s)) toks.add("metal_shark");
  if (/safe\s+boat/.test(s)) toks.add("safe_boats");
  return toks;
}

function buildHullLookup(dirPath) {
  // Map hullNo -> [{ vesselId, vesselName, builders: Set }]
  const byHull = new Map();
  const primaryName = new Map();
  for (const fn of ["vessels_summary.csv", "dropped_entries.csv"]) {
    const full = path.join(dirPath, fn);
    if (!fs.existsSync(full)) continue;
    const { records } = parseCsv(fs.readFileSync(full, "utf8"));
    for (const r of records) {
      const vid = (r.vessel_id || "").trim();
      if (!vid) continue;
      const vname = (r.vessel_name || "").trim();
      primaryName.set(vid, normAlias(vname));
      const builders = builderTokens((r.builder_shipyard || "") + " " + vname);
      const hullField = (r.hull_no || "").trim();
      const hulls = new Set();
      if (hullField) {
        for (const h of hullField.split(/[;,|]/)) {
          const clean = h.trim().replace(/^hull\s*#?\s*/i, "").toUpperCase();
          if (clean) hulls.add(clean);
        }
      }
      const hm = vname.match(/\bhull\s*#?\s*([a-z0-9-]+)\b/i);
      if (hm) hulls.add(hm[1].toUpperCase());
      for (const h of hulls) {
        if (!byHull.has(h)) byHull.set(h, []);
        byHull.get(h).push({ vesselId: vid, vesselName: vname, builders });
      }
    }
  }
  return { byHull, primaryName };
}

function extractFilenameVesselAlias(baseName) {
  const stem = baseName.replace(/\.[a-z0-9]{1,5}$/i, "").trim();
  const hullMatch = stem.match(/\bhull\s*#?\s*([0-9]{2,5}[a-z]?)\b/i);
  if (!hullMatch) return null;
  const hullNo = hullMatch[1].toUpperCase();

  // Extract explicit vessel-prefixed name (MV / M/V / T/V / R/V / USCGC / USNS / USS)
  const vm = stem.match(/\b(?:m\/?v|t\/?v|r\/?v|uscgc|usns|uss)\s+([A-Za-z][A-Za-z0-9 .&'/-]{2,50}?)(?=\s*[-–—]|\s+hull\b|\s+ffs\b|\s+job\b|\s+manual|\s+packing|$)/i);
  if (!vm) return null;
  const rawName = vm[1].replace(/[-–—\s]+$/, "").trim();
  if (!isCleanText(rawName, 60)) return null;
  if (/^(hull|ffs|job|manual|packing|quote|invoice|drawing)\b/i.test(rawName)) return null;
  return { hullNo, alias: rawName, builders: builderTokens(stem) };
}

export async function extractV4Csvs({ dirPath, outDir, repoRoot = REPO_ROOT }) {
  if (isInsideRepo(outDir, repoRoot)) {
    throw new Error("Refusing to write V4 extract CSVs inside the repository. Pick an output folder outside the repo, such as /tmp/vessels-v4-extract.");
  }
  fs.mkdirSync(outDir, { recursive: true });

  const { byHull, primaryName } = buildHullLookup(dirPath);

  const aliasPath = path.join(outDir, "v4_alias_extra.csv");
  const orgPath = path.join(outDir, "v4_org_alias.csv");

  const aliasSeen = new Set();
  const aliasRows = [];
  const aliasBySource = {};

  function addAlias(row) {
    const vid = (row.vessel_id || "").trim();
    const alias = (row.alias || "").trim();
    if (!vid || !isCleanText(alias, 120)) return;
    const norm = normAlias(alias);
    if (!norm || norm.length < 2) return;
    const key = [vid, norm, row.source_kind].join("|");
    if (aliasSeen.has(key)) return;
    aliasSeen.add(key);
    aliasBySource[row.source_kind] = (aliasBySource[row.source_kind] || 0) + 1;
    aliasRows.push({
      vessel_id: vid,
      alias,
      source_kind: row.source_kind,
      source_key: row.source_key || "",
      confidence: row.confidence || "medium",
      review_state: row.review_state || "approved",
    });
  }

  // 1. Derived aliases from equipment raw_vessel_string (e.g. T12 "USNS John Lewis" -> TAO 205)
  const rawOrgs = new Set();
  for (const fn of ["vessel_equipment.csv", "dropped_equipment.csv"]) {
    const full = path.join(dirPath, fn);
    if (!fs.existsSync(full)) continue;
    const { records } = parseCsv(fs.readFileSync(full, "utf8"));
    for (const r of records) {
      const vid = (r.vessel_id || "").trim();
      const rawV = (r.raw_vessel_string || "").trim();
      if (vid && rawV && isCleanText(rawV, 120)) {
        const norm = normAlias(rawV);
        if (norm && norm !== primaryName.get(vid)) {
          addAlias({
            vessel_id: vid,
            alias: rawV,
            source_kind: "equipment",
            source_key: "eq:" + createHash("md5").update(vid + "|" + norm, "utf8").digest("hex").slice(0, 12),
            confidence: "high",
            review_state: "approved",
          });
        }
      }
      const org = (r.counterpart_organization || "").trim();
      if (org) {
        for (const o of org.split(/[;|]/)) {
          const clean = o.trim();
          if (clean) rawOrgs.add(clean);
        }
      }
    }
  }

  // Also collect orgs from vessels_summary.csv and dropped_entries.csv
  for (const fn of ["vessels_summary.csv", "dropped_entries.csv"]) {
    const full = path.join(dirPath, fn);
    if (!fs.existsSync(full)) continue;
    const { records } = parseCsv(fs.readFileSync(full, "utf8"));
    for (const r of records) {
      const org = (r.counterpart_organization || "").trim();
      if (org) {
        for (const o of org.split(/[;|]/)) {
          const clean = o.trim();
          if (clean) rawOrgs.add(clean);
        }
      }
    }
  }

  // 2. Derived aliases from raw/files.txt job-manual / vessel-prefixed filenames (e.g. T2 "Mary McAllister" -> W&D Hull 140)
  const filesTxt = path.join(dirPath, "raw", "files.txt");
  if (fs.existsSync(filesTxt)) {
    const rl = readline.createInterface({ input: fs.createReadStream(filesTxt, "utf8"), crlfDelay: Infinity });
    for await (const line of rl) {
      const p = line.trim();
      if (!p) continue;
      const parsed = extractFilenameVesselAlias(path.basename(p));
      if (!parsed) continue;
      const candidates = byHull.get(parsed.hullNo);
      if (!candidates || candidates.length === 0) continue;

      let matched = [];
      if (parsed.builders.size > 0) {
        matched = candidates.filter((c) => {
          for (const b of parsed.builders) if (c.builders.has(b)) return true;
          return false;
        });
      }
      if (matched.length === 0 && candidates.length === 1) {
        matched = candidates;
      }
      // Only attach when builder+hull narrows to at most 3 vessel entries (never broadcast across ambiguous hulls)
      if (matched.length >= 1 && matched.length <= 3) {
        const skey = "file:" + createHash("md5").update(p, "utf8").digest("hex");
        for (const c of matched) {
          if (normAlias(parsed.alias) === primaryName.get(c.vesselId)) continue;
          addAlias({
            vessel_id: c.vesselId,
            alias: parsed.alias,
            source_kind: "file_name",
            source_key: skey,
            confidence: "medium",
            review_state: "needs_review",
          });
        }
      }
    }
  }

  // 3. Confirmed organization aliases (legal-suffix-stripped canonical pairs)
  const orgSeen = new Set();
  const orgRows = [];
  for (const org of rawOrgs) {
    if (!isCleanText(org, 160)) continue;
    const canonNorm = normOrg(org);
    if (!canonNorm || canonNorm.length < 3) continue;
    const stripped = org.replace(LEGAL_SUFFIX_RE, "").replace(/[,\s]+$/, "").trim();
    if (stripped && isCleanText(stripped, 160)) {
      const sNorm = normOrg(stripped);
      if (sNorm.length >= 3 && sNorm !== canonNorm) {
        const key = sNorm + "|" + canonNorm;
        if (!orgSeen.has(key)) {
          orgSeen.add(key);
          orgRows.push({ alias: stripped, canonical_org: org, source_kind: "vessel_org" });
        }
      }
    }
    // Also map "&" <-> "and" when present
    if (org.includes("&")) {
      const alt = org.replace(/\s*&\s*/g, " and ").replace(LEGAL_SUFFIX_RE, "").trim();
      const aNorm = normOrg(alt);
      if (alt && isCleanText(alt, 160) && aNorm.length >= 3 && aNorm !== canonNorm) {
        const key = aNorm + "|" + canonNorm;
        if (!orgSeen.has(key)) {
          orgSeen.add(key);
          orgRows.push({ alias: alt, canonical_org: org, source_kind: "vessel_org" });
        }
      }
    }
  }

  const aliasCols = ["vessel_id", "alias", "source_kind", "source_key", "confidence", "review_state"];
  fs.writeFileSync(
    aliasPath,
    aliasCols.join(",") + "\n" + aliasRows.map((r) => aliasCols.map((c) => csvEsc(r[c])).join(",")).join("\n") + (aliasRows.length ? "\n" : ""),
    "utf8"
  );

  const orgCols = ["alias", "canonical_org", "source_kind"];
  fs.writeFileSync(
    orgPath,
    orgCols.join(",") + "\n" + orgRows.map((r) => orgCols.map((c) => csvEsc(r[c])).join(",")).join("\n") + (orgRows.length ? "\n" : ""),
    "utf8"
  );

  return {
    aliasPath,
    orgPath,
    counts: {
      v4_alias_extra: aliasRows.length,
      v4_org_alias: orgRows.length,
    },
    aliasBySource,
  };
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
      console.error("Usage: node scripts/vessels-v4-extract.mjs --dir <vessels-dir> --out <out-dir-outside-repo>");
      process.exit(2);
    }
    const res = await extractV4Csvs({ dirPath: args.dir, outDir: args.out });
    console.log(JSON.stringify({ ok: true, ...res }, null, 2));
  } catch (err) {
    console.error(err.message || err);
    process.exit(1);
  }
}
