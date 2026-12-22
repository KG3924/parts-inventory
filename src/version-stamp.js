const SHOP_TZ = "America/Chicago";

export function shortSha(value) {
  const hex = String(value || "").trim().toLowerCase().replace(/[^0-9a-f]/g, "");
  return hex.length >= 7 ? hex.slice(0, 7) : "unknown";
}

export function formatChicagoStamp(iso) {
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return "";
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone: SHOP_TZ,
    month: "short",
    day: "numeric",
    year: "numeric",
    hour: "numeric",
    minute: "2-digit",
    hour12: true
  }).formatToParts(date);
  const get = type => (parts.find(part => part.type === type) || {}).value || "";
  return get("month") + " " + get("day") + ", " + get("year") + " " + get("hour") + ":" + get("minute") + " " + get("dayPeriod") + " CT";
}

export function formatVersionLine(build) {
  const sha = shortSha(build && build.sha);
  const when = formatChicagoStamp(build && build.builtAt);
  return when ? "Version " + sha + " · " + when : "Version " + sha;
}

export function newerBuildAvailable(runningSha, remote) {
  if (!remote || !remote.sha) return false;
  const next = shortSha(remote.sha);
  const current = shortSha(runningSha);
  return next !== "unknown" && current !== "unknown" && next !== current;
}

function bakedBuild() {
  const sha = typeof __APP_SHA__ === "string" ? __APP_SHA__ : "";
  const builtAt = typeof __APP_BUILT_AT__ === "string" ? __APP_BUILT_AT__ : "";
  return { sha, builtAt };
}

function versionUrl() {
  const url = new URL("version.json", window.location.href);
  url.searchParams.set("t", String(Date.now()));
  return url.toString();
}

async function readServedBuild() {
  const res = await fetch(versionUrl(), { cache: "no-store" });
  if (!res.ok) return null;
  return res.json();
}

function setUpdateHint(show) {
  const hint = document.getElementById("app-version-update");
  if (!hint) return;
  hint.hidden = !show;
}

async function checkServedBuild(running) {
  try {
    const remote = await readServedBuild();
    setUpdateHint(newerBuildAvailable(running.sha, remote));
  } catch (e) {
    setUpdateHint(false);
  }
}

export function installVersionStamp() {
  const line = document.getElementById("app-version");
  if (!line) return;
  const running = bakedBuild();
  line.textContent = formatVersionLine(running);
  const reload = document.getElementById("app-version-reload");
  if (reload) reload.addEventListener("click", () => { window.location.reload(); });
  checkServedBuild(running);
  const moreBtn = document.getElementById("home-more-btn");
  if (moreBtn) moreBtn.addEventListener("click", () => { checkServedBuild(running); });
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "visible") checkServedBuild(running);
  });
}
