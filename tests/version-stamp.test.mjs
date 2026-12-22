import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import {
  formatChicagoStamp,
  formatVersionLine,
  newerBuildAvailable,
  shortSha
} from "../src/version-stamp.js";
import { resolveBuildVersion } from "../src/build-version.js";

const html = readFileSync(fileURLToPath(new URL("../index.html", import.meta.url)), "utf8");

test("short SHA is the first 7 hex characters", () => {
  assert.equal(shortSha("a1b2c3d4e5f67890"), "a1b2c3d");
  assert.equal(shortSha("A1B2C3D"), "a1b2c3d");
  assert.equal(shortSha(""), "unknown");
});

test("build stamp uses America/Chicago, including the CT label", () => {
  assert.equal(formatChicagoStamp("2026-12-22T13:05:00.000Z"), "Dec 22, 2026 7:05 AM CT");
  assert.equal(formatChicagoStamp("2026-07-04T17:05:00.000Z"), "Jul 4, 2026 12:05 PM CT");
});

test("version line is SHA plus Chicago build time", () => {
  assert.equal(
    formatVersionLine({ sha: "a1b2c3d4e5", builtAt: "2026-12-22T13:05:00.000Z" }),
    "Version a1b2c3d · Dec 22, 2026 7:05 AM CT"
  );
});

test("a newer served SHA is treated as an available update", () => {
  assert.equal(newerBuildAvailable("a1b2c3d", { sha: "fffffff", builtAt: "2026-12-22T14:00:00.000Z" }), true);
  assert.equal(newerBuildAvailable("a1b2c3d", { sha: "a1b2c3d4e5", builtAt: "2026-12-22T13:05:00.000Z" }), false);
  assert.equal(newerBuildAvailable("a1b2c3d", null), false);
});

test("More page ends with the running version stamp", () => {
  const moreStart = html.indexOf('<div id="data" class="panel">');
  const moreEnd = html.indexOf('<nav class="tabs"', moreStart);
  assert.ok(moreStart >= 0 && moreEnd > moreStart, "More panel is missing");
  const more = html.slice(moreStart, moreEnd);
  const stampAt = more.indexOf('id="app-version"');
  const dangerAt = more.indexOf("danger-zone");
  assert.ok(stampAt > dangerAt && dangerAt >= 0, "version stamp should sit at the bottom of More");
  assert.match(more, /id="app-version-update"/);
});

test("build version prefers the GitHub commit and records an ISO build time", () => {
  const built = resolveBuildVersion({ GITHUB_SHA: "abcdef1234567890" }, new Date("2026-12-22T13:05:00.000Z"), () => "ignored");
  assert.equal(built.sha, "abcdef1");
  assert.equal(built.builtAt, "2026-12-22T13:05:00.000Z");
});
