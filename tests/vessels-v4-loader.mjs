import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { extractV4Csvs } from "../scripts/vessels-v4-extract.mjs";
import { loadAndValidateV4, generateV4SqlBundle } from "../scripts/vessels-v4-load.mjs";

function makeZzV4Input() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "vessels-v4-in-"));
  fs.mkdirSync(path.join(dir, "raw"), { recursive: true });
  fs.writeFileSync(
    path.join(dir, "vessels_summary.csv"),
    [
      "vessel_id,vessel_name,level,hull_no,class/type,builder_shipyard,counterpart_organization",
      "ZZ-TAO-205,ZZ TAO 205,vessel,205,T-AO,ZZ Shipyard,ZZ Marine Services LLC",
      "ZZ-HULL-140,ZZ W&D Hull 140,vessel,140,Tug,Washburn & Doughty,ZZ Towing & Salvage Inc.",
    ].join("\n") + "\n"
  );
  fs.writeFileSync(
    path.join(dir, "vessel_equipment.csv"),
    [
      "vessel_id,model_or_part_no,counterpart_organization,raw_vessel_string",
      "ZZ-TAO-205,IM-TAO-1279-233-001,ZZ Marine Services LLC,USNS ZZ Lewis",
      "ZZ-TAO-205,IM-TAO-1279-233-002,ZZ Marine Services LLC,bad@example.test",
    ].join("\n") + "\n"
  );
  fs.writeFileSync(
    path.join(dir, "raw", "files.txt"),
    [
      "In-Mar Systems - Documents/Job Manuals/FFS/Washburn & Doughty - MV ZZ McAllister-Hull 140.rtf",
      "In-Mar Systems - Documents/Quotes/Unrelated.pdf",
    ].join("\n") + "\n"
  );
  return dir;
}

test("V4 extractor captures equipment and filename aliases, strips legal suffixes on orgs, and drops contact text", async () => {
  const inDir = makeZzV4Input();
  const outDir = fs.mkdtempSync(path.join(os.tmpdir(), "vessels-v4-ext-"));
  try {
    const res = await extractV4Csvs({ dirPath: inDir, outDir });
    assert.equal(res.counts.v4_alias_extra, 2);
    assert.ok(res.counts.v4_org_alias >= 2);

    const aliasCsv = fs.readFileSync(res.aliasPath, "utf8");
    assert.ok(aliasCsv.includes("USNS ZZ Lewis"));
    assert.ok(aliasCsv.includes("ZZ McAllister"));
    assert.equal(aliasCsv.includes("bad@example.test"), false);
    assert.equal(aliasCsv.includes("Washburn & Doughty - MV"), false);

    const orgCsv = fs.readFileSync(res.orgPath, "utf8");
    assert.ok(orgCsv.includes("ZZ Marine Services,ZZ Marine Services LLC,vessel_org"));

    const val = loadAndValidateV4(outDir);
    assert.deepEqual(val.errors, []);
  } finally {
    fs.rmSync(inDir, { recursive: true, force: true });
    fs.rmSync(outDir, { recursive: true, force: true });
  }
});

test("V4 loader refuses backslash-dot line, writes owner check + analyze + timeout + guarded cleanup", async () => {
  const inDir = makeZzV4Input();
  const extDir = fs.mkdtempSync(path.join(os.tmpdir(), "vessels-v4-ext-"));
  const outDir = fs.mkdtempSync(path.join(os.tmpdir(), "vessels-v4-sql-"));
  try {
    await extractV4Csvs({ dirPath: inDir, outDir: extDir });
    const id = "88888888-0000-4000-8000-000000000044";
    const bundle = generateV4SqlBundle({ dirPath: extDir, outDir, label: "ZZ V4 test", batchId: id });
    const driver = fs.readFileSync(path.join(outDir, "load_psql.sql"), "utf8");
    const applyName = bundle.filesWritten.find((n) => n.endsWith("_validate_and_apply.sql"));
    const apply = fs.readFileSync(path.join(outDir, applyName), "utf8");

    assert.ok(driver.includes("postgres.tlxioipgywozonrgjvvs"));
    assert.ok(driver.includes("pg_has_role(current_user"));
    assert.ok(driver.includes("analyze vessels.stg_v4_alias_extra, vessels.stg_v4_org_alias;"));
    assert.ok(driver.includes("delete from vessels.import_batch where id = '" + id + "'::uuid and status = 'staged';"));
    assert.ok(apply.includes("set local statement_timeout = '5min';"));
    assert.ok(apply.includes("analyze vessels.stg_v4_alias_extra, vessels.stg_v4_org_alias;"));

    // Test \. refusal
    fs.writeFileSync(
      path.join(extDir, "v4_alias_extra.csv"),
      'vessel_id,alias,source_kind,source_key,confidence,review_state\nZZ-TAO-205,"ZZ\n\\.\nBad",equipment,eq:1,high,approved\n'
    );
    const bad = loadAndValidateV4(extDir);
    assert.ok(bad.errors.some((e) => e.includes("exactly \\.")), JSON.stringify(bad.errors));
  } finally {
    fs.rmSync(inDir, { recursive: true, force: true });
    fs.rmSync(extDir, { recursive: true, force: true });
    fs.rmSync(outDir, { recursive: true, force: true });
  }
});
