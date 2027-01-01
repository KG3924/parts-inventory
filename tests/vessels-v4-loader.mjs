import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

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
import { spawnSync } from "node:child_process";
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
      "ZZ Alpha - Documents/Job Manuals/FFS/Washburn & Doughty - MV ZZ McAllister-Hull 140.rtf",
      "ZZ Alpha - Documents/Quotes/Unrelated.pdf",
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
    assertStageOnlyBundle(outDir);

    assert.ok(driver.includes("postgres.<project-ref>"));
    assert.ok(driver.includes("pg_has_role(current_user"));
    assert.ok(driver.includes("analyze vessels.stg_v4_alias_extra, vessels.stg_v4_org_alias;"));
    assert.ok(driver.includes("delete from vessels.import_batch where id = '" + id + "'::uuid and status = 'staged';"));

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


test("V4 staging copies share one transaction and staged-only cleanup removes both staging tables", async (t) => {
  const schema = fs.readFileSync(new URL("../schema/ves4_aliases_parts.sql", import.meta.url), "utf8");
  const start = schema.indexOf("-- Deleting a failed staged batch");
  const end = schema.indexOf("-- 7. RLS and table grants", start);
  assert.ok(start >= 0 && end > start, "staging foreign key block missing");
  const fkBlock = schema.slice(start, end);
  assert.ok(fkBlock.includes("array['stg_v4_alias_extra', 'stg_v4_org_alias']"));
  assert.ok(fkBlock.includes("foreign key (batch_id) references vessels.import_batch (id) on delete cascade"));

  const inDir = makeZzV4Input();
  const extDir = fs.mkdtempSync(path.join(os.tmpdir(), "vessels-v4-ext-"));
  const outDir = fs.mkdtempSync(path.join(os.tmpdir(), "vessels-v4-sql-"));
  try {
    await extractV4Csvs({ dirPath: inDir, outDir: extDir });
    const id = "88888888-0000-4000-8000-000000000045";
    generateV4SqlBundle({ dirPath: extDir, outDir, label: "ZZ V4 atomic test", batchId: id });
    const driverPath = path.join(outDir, "load_psql.sql");
    const driver = fs.readFileSync(driverPath, "utf8");
    const lines = driver.split("\n");
    const copies = lines.map((line, i) => line.startsWith("\\copy ") ? i : -1).filter((i) => i >= 0);
    assert.equal(copies.length, 2);
    assert.equal(copies[1], copies[0] + 1);
    assert.ok(lines[copies[0]].startsWith("\\copy vessels.stg_v4_alias_extra "));
    assert.ok(lines[copies[1]].startsWith("\\copy vessels.stg_v4_org_alias "));
    assert.equal(lines[copies[0] - 1], "begin;");
    assert.equal(lines[copies[1] + 1], "commit;");
    assert.ok(lines.indexOf("\\set ON_ERROR_STOP on") < copies[0]);
    assert.ok(driver.includes("delete from vessels.import_batch where id = '" + id + "'::uuid and status = 'staged';"));

    // Optional execution test against a throwaway local PostgreSQL database.
    const db = process.env.VES4_TEST_PGDATABASE;
    if (!db) {
      t.diagnostic("Database execution skipped; set VES4_TEST_PGDATABASE to a throwaway local database to run it.");
      return;
    }
    assert.ok(!process.env.PGHOST || ["/tmp", "localhost", "127.0.0.1", "/var/run/postgresql"].includes(process.env.PGHOST),
      "VES4_TEST_PGDATABASE must be a local database");

    function psql(args, input) {
      const base = ["-X", "-At", "-P", "pager=off", "-v", "ON_ERROR_STOP=1", "-d", db, ...args];
      const useSudo = process.env.VES4_TEST_PG_SUDO === "1";
      return spawnSync(useSudo ? "sudo" : "psql",
        useSudo ? ["-n", "-u", "postgres", "psql", ...base] : base,
        { input, encoding: "utf8" });
    }
    function sql(query) {
      const r = psql([], query);
      assert.equal(r.status, 0, r.stderr);
      return r.stdout.trim();
    }
    function readable(dir) {
      fs.chmodSync(dir, 0o755);
      for (const name of fs.readdirSync(dir)) {
        const p = path.join(dir, name);
        if (fs.statSync(p).isDirectory()) readable(p); else fs.chmodSync(p, 0o644);
      }
    }

    const stopAt = lines.findIndex((line) => line.startsWith("analyze vessels.stg_v4_alias_extra"));
    assert.ok(stopAt > copies[1]);
    const stagingDriver = path.join(outDir, "staging_only.sql");
    fs.writeFileSync(stagingDriver, lines.slice(0, stopAt).join("\n") + "\n");
    const aliasCsv = path.join(outDir, "copy_csv", "stg_v4_alias_extra.csv");
    const orgCsv = path.join(outDir, "copy_csv", "stg_v4_org_alias.csv");
    const goodOrg = fs.readFileSync(orgCsv, "utf8");
    const cleanup = "delete from vessels.import_batch where id = '" + id + "'::uuid and status = 'staged';";
    function counts() {
      return sql("select (select count(*) from vessels.stg_v4_alias_extra where batch_id = '" + id + "'), " +
                 "(select count(*) from vessels.stg_v4_org_alias where batch_id = '" + id + "');");
    }
    assert.equal(sql("select count(*) from vessels.import_batch where id = '" + id + "';"), "0");

    try {
      readable(outDir);
      fs.writeFileSync(orgCsv, goodOrg + "invalid-uuid,999,ZZ,ZZ,vessel_org\n");
      let r = psql(["-f", stagingDriver]);
      assert.notEqual(r.status, 0, "second copy should fail");
      assert.equal(counts(), "0|0", "failed second copy must roll back the first copy");

      fs.writeFileSync(orgCsv, goodOrg);
      fs.appendFileSync(aliasCsv, "invalid-uuid,999,ZZ,ZZ,equipment,eq:zz,high,approved\n");
      sql(cleanup);
      r = psql(["-f", stagingDriver]);
      assert.notEqual(r.status, 0, "first copy should fail");
      assert.equal(counts(), "0|0");
      sql(cleanup);

      // Regenerate the same batch with valid CSV files and check successful staging.
      generateV4SqlBundle({ dirPath: extDir, outDir, label: "ZZ V4 atomic test", batchId: id });
      readable(outDir);
      r = psql(["-f", stagingDriver]);
      assert.equal(r.status, 0, r.stderr);
      const staged = counts().split("|").map(Number);
      assert.ok(staged[0] > 0 && staged[1] > 0);

      sql("insert into vessels.stg_v4_alias_extra (batch_id, row_no) values ('" + id + "', 999);");
      sql(cleanup);
      assert.equal(counts(), "0|0", "staged-only cleanup must remove rows from both tables");
      assert.equal(sql("select count(*) from vessels.import_batch where id = '" + id + "';"), "0");

      const orphan1 = psql([], "insert into vessels.stg_v4_alias_extra (batch_id, row_no) values ('" + id + "', 1);");
      const orphan2 = psql([], "insert into vessels.stg_v4_org_alias (batch_id, row_no) values ('" + id + "', 1);");
      assert.notEqual(orphan1.status, 0);
      assert.notEqual(orphan2.status, 0);
    } finally {
      psql([], cleanup);
    }
  } finally {
    fs.rmSync(inDir, { recursive: true, force: true });
    fs.rmSync(extDir, { recursive: true, force: true });
    fs.rmSync(outDir, { recursive: true, force: true });
  }
});
