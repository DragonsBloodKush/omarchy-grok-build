// Runs the marketplace's Automated Security Baseline scanner locally, on this repo's tracked files.
// usage: node baseline_check.mjs <marketplace-checkout> <plugin-repo>
// Exit 0 when the outcome is "passed"; 1 for needs-fixes; 3 for review-required (printed, listed).
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const [, , mkt, repo] = process.argv;
const imp = (f) => import(pathToFileURL(join(mkt, "scripts", f)).href);
const { buildSecurityBaseline } = await imp("security-baseline-analysis.mjs");
const scope = await imp("security-baseline-scope.mjs");

const git = (...a) => execFileSync("git", ["-C", repo, ...a], { encoding: "utf8" });
const tracked = git("ls-files", "-s").split("\n").filter(Boolean).map((l) => {
  const [meta, path] = l.split("\t");
  return { path, mode: meta.split(" ")[0] };
});
const files = tracked
  .filter((f) => scope.isSecurityScanPath(f.path))
  .map((f) => ({ ...f, content: readFileSync(join(repo, f.path), "utf8"), binary: false }));
const sha = git("rev-parse", "HEAD").trim();
const report = buildSecurityBaseline({
  repository: "example/omarchy-grok-build",
  repoUrl: "https://github.com/example/omarchy-grok-build",
  commitSha: sha,
  files,
});
console.log(`scanned ${files.length} files; outcome: ${report.outcome}`);
for (const f of report.findings) console.log(`  FINDING ${f.ruleId}: ${f.title}\n    ${JSON.stringify(f.evidence)}`);
for (const c of report.capabilities) console.log(`  capability ${c.id}: ${c.evidence.map((e) => `${e.path}:${e.line} ${e.snippet}`).join(" | ")}`);
process.exit(report.outcome === "passed" ? 0 : report.outcome === "review-required" ? 3 : 1);
