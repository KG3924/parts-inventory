import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { extractReferenceCsv } from "../scripts/vessels-v3-extract-refs.mjs";
import { loadAndValidateRefs, generateRefSqlBundle } from "../scripts/vessels-v3-load.mjs";

function makeZzExtractInput() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "vessels-v3-in-"));
  fs.mkdirSync(path.join(dir, "raw"), { recursive: true });
  fs.writeFileSync(
    path.join(dir, "vessel_drawings.csv"),
    [
      "vessel_id,drawing_no,title_from_filename,file_date,drawing_path,assigned",
      "ZZ-V-1,140-08D,ZZ Layout A105024-1,2025-01-01,In-Mar Systems - Documents/Drawings/140-08D.dwg,yes",
    ].join("\n") + "\n"
  );
  fs.writeFileSync(
    path.join(dir, "vessel_emails.csv"),
    [
      "vessel_id,subject,first_date,last_date,saved_file_path,mailbox,counterpart_organization,messages_in_thread",
      "ZZ-V-1,FFS Order No:A105024-2 PO 88991,2026-12-01,2026-12-02,In-Mar Systems - Documents/Mail/ZZ.msg,ZZ,ZZ Co,1",
    ].join("\n") + "\n"
  );
  fs.writeFileSync(
    path.join(dir, "raw", "qi_snapshot.jsonl"),
    JSON.stringify({
      path: "In-Mar Solutions - Documents/Quotes/Q260123.pdf",
      text: "NSN 0012-01-618-8813 part IM-1279-233 solicitation SPE7M4-27-T-9999 contact bad@example.test bank acct 9999999999",
    }) + "\n"
  );
  return dir;
}

test("V3 extractor emits identifiers only, keeps NSN leading zeros and FFS suffixes, and strips contacts/raw text", async () => {
  const inDir = makeZzExtractInput();
  const outDir = fs.mkdtempSync(path.join(os.tmpdir(), "vessels-v3-ext-"));
  try {
    const res = await extractReferenceCsv({ dirPath: inDir, outDir });
    assert.ok(res.total >= 5);
    const csv = fs.readFileSync(res.outPath, "utf8");
    assert.ok(csv.includes("0012-01-618-8813"));
    assert.ok(csv.includes("A105024-1"));
    assert.ok(csv.includes("A105024-2"));
    assert.ok(csv.includes("SPE7M4-27-T-9999"));
    assert.ok(csv.includes("140-08D"));
    assert.equal(csv.includes("bad@example.test"), false);
    assert.equal(csv.includes("bank acct"), false);

    const val = loadAndValidateRefs(res.outPath);
    assert.deepEqual(val.errors, []);
    assert.equal(val.counts.nsn, 1);
    assert.equal(val.counts.ffs_order, 2);
    assert.equal(val.counts.solicitation, 1);
  } finally {
    fs.rmSync(inDir, { recursive: true, force: true });
    fs.rmSync(outDir, { recursive: true, force: true });
  }
});

test("V3 loader refuses backslash-dot line, writes owner check + analyze + timeout + guarded cleanup", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "vessels-v3-csv-"));
  const out = fs.mkdtempSync(path.join(os.tmpdir(), "vessels-v3-sql-"));
  try {
    const goodCsv = path.join(dir, "reference_extract.csv");
    fs.writeFileSync(
      goodCsv,
      [
        "path,ref_type,ref_value,company,vessel_hint,source_kind,part_code,confidence,vessel_id,source_key",
        "In-Mar Systems - Documents/Quotes/ZZ.pdf,nsn,3020-01-618-8813,S,,raw_quote,ZZ-PART-1,high,ZZ-V-1,",
      ].join("\n") + "\n"
    );
    const id = "88888888-0000-4000-8000-000000000001";
    const bundle = generateRefSqlBundle({ filePath: goodCsv, outDir: out, label: "ZZ V3 test", batchId: id });
    const driver = fs.readFileSync(path.join(out, "load_psql.sql"), "utf8");
    const applyName = bundle.filesWritten.find((n) => n.endsWith("_validate_and_apply.sql"));
    const apply = fs.readFileSync(path.join(out, applyName), "utf8");

    assert.ok(driver.includes("postgres.tlxioipgywozonrgjvvs"));
    assert.ok(driver.includes("pg_has_role(current_user"));
    assert.ok(driver.includes("analyze vessels.stg_reference_extract;"));
    assert.ok(driver.includes("delete from vessels.import_batch where id = '" + id + "'::uuid and status = 'staged';"));
    assert.ok(apply.includes("set local statement_timeout = '5min';"));
    assert.ok(apply.includes("analyze vessels.stg_reference_extract;"));

    // Now test \. refusal
    const badCsv = path.join(dir, "bad.csv");
    fs.writeFileSync(
      badCsv,
      'path,ref_type,ref_value,company,vessel_hint,source_kind\n"ZZ\n\\.\npath",ffs_order,A105024-1,S,,file_name\n'
    );
    const badRes = loadAndValidateRefs(badCsv);
    assert.ok(badRes.errors.some((e) => e.includes("exactly \\.")), JSON.stringify(badRes.errors));
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
    fs.rmSync(out, { recursive: true, force: true });
  }
});
