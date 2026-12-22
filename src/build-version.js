import { execFileSync } from "node:child_process";
import { shortSha } from "./version-stamp.js";

function gitHead() {
  try {
    return execFileSync("git", ["rev-parse", "HEAD"], { encoding: "utf8" }).trim();
  } catch (e) {
    return "";
  }
}

export function resolveBuildVersion(env = process.env, now = new Date(), gitSha = gitHead) {
  const raw = (env && env.GITHUB_SHA) || gitSha() || "";
  return { sha: shortSha(raw), builtAt: now.toISOString() };
}
