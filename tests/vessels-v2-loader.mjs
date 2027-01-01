import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import {
  parseCsv,
  contactHasPhone,
  loadAndValidate,
  generateSqlBundle,
  isInsideRepo,
} from "../scripts/vessels-v2-load.mjs";

function assertStageOnlyBundle(outDir) {
  const names = fs.readdirSync(outDir, { recursive: true, withFileTypes: true })
    .filter((e) => e.isFile())
    .map((e) => path.join(e.parentPath ?? e.path, e.name));
  assert.equal(names.some((n) => n.endsWith("_validate_and_apply.sql")), false, "no legacy apply file is generated");
  for (const n of names) {
    const text = fs.readFileSync(n, "utf8");
    assert.doesNotMatch(text, /ves2_apply_batch|ves3_apply_ref_batch|ves4_apply_batch/, n + " must not call a legacy apply");
    assert.doesNotMatch(text, /ves2_rollback_batch|ves3_rollback_batch|ves4_rollback_batch|ves3_extract_from_archive/, n + " must not call a legacy rollback or extract");
    assert.doesNotMatch(text, /postgres\.[a-z]{20}\b/, n + " must not print a real project ref");
  }
  const driver = fs.readFileSync(path.join(outDir, "load_psql.sql"), "utf8");
  assert.ok(driver.includes("-- STAGE ONLY:"), "driver says it is stage only");
  assert.ok(driver.includes("do $stage_guard$"), "driver refuses to restage a used batch");
  assert.ok(driver.includes("as staged_batch_id"), "driver prints the staged batch id");
}

function makeZzCsvDir() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "vessels-v2-zz-"));
  fs.writeFileSync(
    path.join(dir, "vessels_summary.csv"),
    [
      "vessel_id,vessel_name,level,hull_no,class/type,builder_shipyard,last_contact,last_contact_basis,confidence,doc_backed_equipment,first_seen,documents_with_contents,drawing_files,email_threads,raw_names,aliases,former_names,merged_from_keys,counterpart_organization,contacts,level_note,shared_doc_rows",
      'ZZ-V-1,"M/V ZZ Test Boat",vessel,140,ZZ Tug,ZZ Yard,2026-12-01,quote,high,yes,2020-01-01,1,1,1,"ZZ Test Boat | ZZ Hull 140",ZZ Boat Alias,,,ZZ Co,"ZZ Name; bad@example.test; 555-010-0199",,0',
    ].join("\n") + "\n"
  );
  fs.writeFileSync(
    path.join(dir, "dropped_entries.csv"),
    [
      "vessel_id,vessel_name,level,hull_no,class/type,builder_shipyard,last_contact,last_contact_basis,confidence,doc_backed_equipment,first_seen,documents_with_contents,drawing_files,email_threads,raw_names,counterpart_organization,level_note,former_names,merged_from_keys",
      "ZZ-D-1,ZZ Generic,non-vessel,140,,,,,n/a,yes,,1,0,0,ZZ Generic,ZZ Co,generic,,",
    ].join("\n") + "\n"
  );
  fs.writeFileSync(
    path.join(dir, "vessel_equipment.csv"),
    [
      "vessel_id,brand_manufacturer,product_family,equipment_family,brand_confidence,classification_signal,record_type,model_or_part_no,qty,doc_date,doc_type,evidence,confidence,shared_document_vessels,source_doc,source,classification_basis,counterpart_organization,raw_vessel_string,original_vessel_key",
      "ZZ-V-1,Wynn,Wiper,Wipers,confirmed,part,quote,IM-1279-233,2,2026-12-01,quote,ZZ ev,high,1,ZZ Beta - Documents/Quotes/ZZ.pdf,SharePoint,part,ZZ Co,ZZ Test Boat,ZZ-V-1",
    ].join("\n") + "\n"
  );
  fs.writeFileSync(
    path.join(dir, "dropped_equipment.csv"),
    [
      "vessel_id,brand_manufacturer,product_family,equipment_family,brand_confidence,classification_signal,record_type,model_or_part_no,qty,doc_date,doc_type,evidence,confidence,shared_document_vessels,source_doc,source,classification_basis,counterpart_organization,raw_vessel_string,original_vessel_key",
      "ZZ-D-1,FFS,Monitor,Firefighting,confirmed,part,quote,ZZ-MON-1,1,2024-05-01,quote,ZZ ev,medium,1,ZZ Alpha - Documents/Quotes/ZZ-D.pdf,SharePoint,part,ZZ Co,ZZ Generic,ZZ-D-1",
    ].join("\n") + "\n"
  );
  fs.writeFileSync(
    path.join(dir, "vessel_drawings.csv"),
    [
      "vessel_id,drawing_no,title_from_filename,file_date,drawing_path,assigned",
      "ZZ-V-1,ZZ-1,ZZ Layout,2025-01-01,ZZ Alpha - Documents/Drawings/ZZ-1.dwg,yes",
    ].join("\n") + "\n"
  );
  fs.writeFileSync(
    path.join(dir, "vessel_emails.csv"),
    [
      "vessel_id,subject,first_date,last_date,saved_file_path,mailbox,counterpart_organization,messages_in_thread",
      "ZZ-V-1,ZZ Outlook Subject,2026-12-01,2026-12-02,,ZZ Outlook,ZZ Co,1",
    ].join("\n") + "\n"
  );
  fs.writeFileSync(
    path.join(dir, "possible_duplicates.csv"),
    "vessel_id_a,vessel_id_b,reason,confidence,decision\n"
  );
  fs.writeFileSync(
    path.join(dir, "cleanup_log.csv"),
    [
      "source_id,target_id,action,source_name,target_name,reason,records",
      "ZZ-OLD-1,ZZ-V-1,merge,ZZ Old,ZZ Test Boat,dup,1",
    ].join("\n") + "\n"
  );
  return dir;
}

test("parseCsv handles quoted fields, commas, and BOM", () => {
  const { headers, records } = parseCsv('\uFEFFa,b\n"hello, ""world""",2\n');
  assert.deepEqual(headers, ["a", "b"]);
  assert.equal(records.length, 1);
  assert.equal(records[0].a, 'hello, "world"');
  assert.equal(records[0].b, "2");
});

test("contactHasPhone matches V1 contact rules", () => {
  assert.equal(contactHasPhone("+44 1234 567890"), true);
  assert.equal(contactHasPhone("(123) 456-7890"), true);
  assert.equal(contactHasPhone("07123456789"), true);
  assert.equal(contactHasPhone("Inmar 2000 Ltd"), false);
  assert.equal(contactHasPhone("Hull 12345678"), false);
});

test("loadAndValidate reports counts and strips bad contacts", () => {
  const dir = makeZzCsvDir();
  try {
    const res = loadAndValidate(dir);
    assert.deepEqual(res.errors, []);
    assert.equal(res.counts.vessels_summary, 1);
    assert.equal(res.counts.dropped_entries, 1);
    assert.equal(res.counts.outlook_only_emails, 1);
    assert.equal(res.counts.contacts_total, 3);
    assert.equal(res.counts.contacts_stripped, 2);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test("generateSqlBundle writes outside repo and refuses writing inside repo", () => {
  const dir = makeZzCsvDir();
  const out = fs.mkdtempSync(path.join(os.tmpdir(), "vessels-v2-out-"));
  try {
    assert.equal(isInsideRepo(out), false);
    assert.throws(
      () => generateSqlBundle({ dirPath: dir, outDir: path.join(process.cwd(), "tmp-bad") }),
      /Refusing to write staged SQL inside the repository/
    );
    const res = generateSqlBundle({ dirPath: dir, outDir: out, label: "ZZ test" });
    assert.ok(res.filesWritten.includes("00_batch_start.sql"));
    assert.ok(fs.existsSync(path.join(out, "load_psql.sql")));
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
    fs.rmSync(out, { recursive: true, force: true });
  }
});

test("loader refuses a field containing a line that is exactly backslash-dot", () => {
  const dir = makeZzCsvDir();
  try {
    const f = path.join(dir, "vessel_drawings.csv");
    fs.appendFileSync(f, 'ZZ-V-1,ZZ-2,"ZZ title\n\\.\nmore",2025-01-01,ZZ Alpha - Documents/Drawings/ZZ-2.dwg,yes\n');
    const res = loadAndValidate(dir);
    assert.ok(res.errors.some((e) => e.includes("vessel_drawings.csv") && e.includes("exactly \\.")), JSON.stringify(res.errors));
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test("generated load_psql.sql is stage-only and analyzes staging tables", () => {
  const dir = makeZzCsvDir();
  const out = fs.mkdtempSync(path.join(os.tmpdir(), "vessels-v2-out-"));
  try {
    const res = generateSqlBundle({ dirPath: dir, outDir: out, label: "ZZ test" });
    const driver = fs.readFileSync(path.join(out, "load_psql.sql"), "utf8");
    assertStageOnlyBundle(out);
    const analyze = "do $analyze$ declare t text; begin foreach t in array array['stg_vessels_summary','stg_dropped_entries','stg_equipment','stg_drawings','stg_emails','stg_possible_duplicates','stg_cleanup_log','stg_reference_extract','stg_v4_alias_extra','stg_v4_org_alias'] loop if to_regclass('vessels.' || t) is not null then execute format('analyze vessels.%I', t); end if; end loop; end $analyze$;";
    const lines = driver.split("\n");
    const commitIdx = lines.lastIndexOf("commit;");
    assert.equal(lines[commitIdx + 1].startsWith("--"), true);
    assert.equal(lines[commitIdx + 2], analyze);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
    fs.rmSync(out, { recursive: true, force: true });
  }
});

test("generated files require the table owner and print the guarded failed-copy cleanup", () => {
  const dir = makeZzCsvDir();
  const out = fs.mkdtempSync(path.join(os.tmpdir(), "vessels-v2-out-"));
  try {
    const id = "55555555-0000-4000-8000-000000000001";
    const res = generateSqlBundle({ dirPath: dir, outDir: out, label: "ZZ test", batchId: id });
    const driver = fs.readFileSync(path.join(out, "load_psql.sql"), "utf8");
    const start = fs.readFileSync(path.join(out, "00_batch_start.sql"), "utf8");
    assertStageOnlyBundle(out);
    for (const text of [driver, start]) {
      assert.ok(text.includes("Connect as the postgres role."));
      assert.ok(text.includes("postgres.<project-ref>"));
    }
    assert.ok(driver.indexOf("pg_has_role(current_user") > -1);
    assert.ok(driver.indexOf("pg_has_role(current_user") < driver.indexOf("00_batch_start.sql"));
    assert.ok(driver.includes("delete from vessels.import_batch where id = '" + id + "'::uuid and status = 'staged';"));
    assert.ok(driver.includes("The status guard stops this from wiping batch_id on an applied batch."));
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
    fs.rmSync(out, { recursive: true, force: true });
  }
});

test("V2 loader requires dropped_equipment.csv unless allowMissing includes dropped_equipment", () => {
  const dir = makeZzCsvDir();
  try {
    fs.unlinkSync(path.join(dir, "dropped_equipment.csv"));
    const failRes = loadAndValidate(dir);
    assert.ok(
      failRes.errors.some((e) => e.includes("dropped_equipment.csv") && e.includes("--allow-missing dropped_equipment")),
      JSON.stringify(failRes.errors)
    );
    const okRes = loadAndValidate(dir, { allowMissing: ["dropped_equipment"] });
    assert.deepEqual(okRes.errors, []);
    assert.equal(okRes.counts.dropped_equipment, 0);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
