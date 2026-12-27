import assert from "node:assert/strict";
import test from "node:test";
import {
  bulkWebsitePayload,
  isShownOnWebsite,
  matchesWebsiteFilter,
  missingWebDescription,
  missingWebsiteColumn,
  websiteFormProblem,
  websitePayloadFromFields,
  websiteRowLabels,
  photoTargetSize,
  PHOTO_MAX_EDGE,
  PHOTO_JPEG_QUALITY,
  isPhotoShownOnWebsite,
  photoWebsiteStateText,
  bulkPhotoPayload
} from "../src/website.js";

const zzBlade = {
  id: "a",
  name: "ZZ Blade 10in",
  part_number: "ZZ-10",
  category: "Blade",
  notes: "internal ZZ note",
  show_on_website: false,
  web_description: "",
  web_fits: "",
  web_lead_time: "",
  web_photo_path: null
};

const zzArm = {
  id: "b",
  name: "ZZ Arm",
  part_number: "ZZ-ARM",
  category: "Arm",
  notes: "shelf ZZ",
  show_on_website: true,
  web_description: "ZZ replacement arm",
  web_fits: "ZZ Wiper 24V",
  web_lead_time: "4 weeks",
  web_photo_path: "b/photo.jpg"
};

const zzMotor = {
  id: "c",
  name: "ZZ Motor 24V",
  part_number: "ZZ-M",
  category: "Motor",
  notes: "",
  show_on_website: true,
  web_description: "   ",
  web_fits: "",
  web_lead_time: "",
  web_photo_path: null
};

test("show on website is off unless the flag is exactly true", () => {
  assert.equal(isShownOnWebsite({ name: "ZZ Blade 10in" }), false);
  assert.equal(isShownOnWebsite({ show_on_website: false }), false);
  assert.equal(isShownOnWebsite({ show_on_website: null }), false);
  assert.equal(isShownOnWebsite({ show_on_website: "true" }), false);
  assert.equal(isShownOnWebsite({ show_on_website: true }), true);
});

test("website filter keeps all, on, or off parts", () => {
  const rows = [zzBlade, zzArm, zzMotor];
  assert.deepEqual(rows.filter(row => matchesWebsiteFilter(row, "All")).map(row => row.id), ["a", "b", "c"]);
  assert.deepEqual(rows.filter(row => matchesWebsiteFilter(row, "On website")).map(row => row.id), ["b", "c"]);
  assert.deepEqual(rows.filter(row => matchesWebsiteFilter(row, "Not on website")).map(row => row.id), ["a"]);
});

test("a ticked part with a blank web description is missing that description", () => {
  assert.equal(missingWebDescription(zzBlade), false);
  assert.equal(missingWebDescription(zzArm), false);
  assert.equal(missingWebDescription(zzMotor), true);
  assert.equal(missingWebDescription({ show_on_website: true }), true);
});

test("list labels use words for on-website and the missing description", () => {
  assert.deepEqual(websiteRowLabels(zzBlade), []);
  assert.deepEqual(websiteRowLabels(zzArm), ["On website", "Photo not on website"]);
  assert.deepEqual(websiteRowLabels(zzMotor), ["On website", "Missing web description"]);
});

test("new and edited form payloads keep the flag off unless staff tick it", () => {
  const off = websitePayloadFromFields({
    showOnWebsite: false,
    webDescription: "  ZZ customer text  ",
    webFits: " ZZ 24V ",
    webLeadTime: " 4 weeks "
  });
  assert.equal(off.show_on_website, false);
  assert.equal(off.web_description, "ZZ customer text");
  assert.equal(off.web_fits, "ZZ 24V");
  assert.equal(off.web_lead_time, "4 weeks");
  const blank = websitePayloadFromFields({
    showOnWebsite: false,
    webDescription: "  ",
    webFits: "",
    webLeadTime: ""
  });
  assert.equal(blank.web_description, null);
  assert.equal(blank.web_fits, null);
  assert.equal(blank.web_lead_time, null);
});

test("form rejects overlong website fields", () => {
  assert.equal(websiteFormProblem({ webDescription: "x".repeat(2001) }), "Web description must be 2000 characters or fewer.");
  assert.equal(websiteFormProblem({ webFits: "x".repeat(201) }), "Fits must be 200 characters or fewer.");
  assert.equal(websiteFormProblem({ webLeadTime: "x".repeat(81) }), "Lead time must be 80 characters or fewer.");
  assert.equal(websiteFormProblem({ webDescription: "ZZ ok", webFits: "ZZ", webLeadTime: "4 weeks" }), "");
});

test("bulk tick writes only the show-on-website flag", () => {
  assert.deepEqual(bulkWebsitePayload(true), { show_on_website: true });
  assert.deepEqual(bulkWebsitePayload(false), { show_on_website: false });
});

test("a missing website column is recognized without treating other columns as website", () => {
  assert.equal(missingWebsiteColumn({ code: "PGRST204", message: "Could not find the 'show_on_website' column" }), true);
  assert.equal(missingWebsiteColumn({ code: "42703", message: "column inventory.web_description does not exist" }), true);
  assert.equal(missingWebsiteColumn({ code: "PGRST204", message: "Could not find the 'vendor_part_number' column" }), false);
  assert.equal(missingWebsiteColumn(null), false);
});

test("show photo on website is off unless a photo exists and the flag is true", () => {
  assert.equal(isPhotoShownOnWebsite({ show_photo_on_website: true }), false);
  assert.equal(isPhotoShownOnWebsite({ web_photo_path: "a/photo.jpg", show_photo_on_website: false }), false);
  assert.equal(isPhotoShownOnWebsite({ web_photo_path: "a/photo.jpg", show_photo_on_website: true }), true);
  assert.equal(photoWebsiteStateText({ web_photo_path: "a/photo.jpg", show_photo_on_website: false }), "Photo not on website");
  assert.equal(photoWebsiteStateText({ web_photo_path: "a/photo.jpg", show_photo_on_website: true }), "Photo on website");
  assert.equal(photoWebsiteStateText({ show_photo_on_website: true }), "");
});

test("photo website payload stays off without a photo", () => {
  const withPhoto = websitePayloadFromFields({
    showOnWebsite: false,
    showPhotoOnWebsite: true,
    hasPhoto: true,
    webDescription: "",
    webFits: "",
    webLeadTime: ""
  });
  assert.equal(withPhoto.show_photo_on_website, true);
  const noPhoto = websitePayloadFromFields({
    showOnWebsite: true,
    showPhotoOnWebsite: true,
    hasPhoto: false,
    webDescription: "ZZ",
    webFits: "",
    webLeadTime: ""
  });
  assert.equal(noPhoto.show_photo_on_website, false);
});

test("bulk photo tick writes only the photo website flag", () => {
  assert.deepEqual(bulkPhotoPayload(true), { show_photo_on_website: true });
  assert.deepEqual(bulkPhotoPayload(false), { show_photo_on_website: false });
});

test("photo resize keeps small pictures and shrinks a large phone photo to the max edge", () => {
  assert.equal(PHOTO_MAX_EDGE, 1600);
  assert.equal(PHOTO_JPEG_QUALITY, 0.82);
  assert.deepEqual(photoTargetSize(800, 600), { width: 800, height: 600 });
  assert.deepEqual(photoTargetSize(4032, 3024), { width: 1600, height: 1200 });
  assert.deepEqual(photoTargetSize(3024, 4032), { width: 1200, height: 1600 });
  assert.deepEqual(photoTargetSize(0, 100), { width: 0, height: 0 });
});
