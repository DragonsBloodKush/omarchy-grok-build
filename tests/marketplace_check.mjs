// Runs the marketplace's own static checks (site/assets/js/compat-check.js) against this repo.
// usage: node marketplace_check.mjs <marketplace-checkout> <plugin-repo>
// Exits non-zero on any error OR warning, so a clean run means "no findings at all".
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const [, , mkt, repo] = process.argv;
const compat = await import(pathToFileURL(join(mkt, "site/assets/js/compat-check.js")).href);
const git = (...a) => execFileSync("git", ["-C", repo, ...a], { encoding: "utf8" });

// `git ls-files -s` lists the index; include untracked-but-not-ignored files too.
const files = git("ls-files", "--cached", "--others", "--exclude-standard", "-z").split("\0").filter(Boolean);
const modes = new Map(git("ls-files", "-s").split("\n").filter(Boolean).map((l) => [l.split("\t")[1], l.split(" ")[0]]));
const treeEntries = files.map((path) => ({ path, type: "blob", mode: modes.get(path) || "100644" }));
const read = (p) => readFileSync(join(repo, p), "utf8");
const manifest = JSON.parse(read("manifest.json"));
const catalog = JSON.parse(readFileSync(join(mkt, "site/catalog.json"), "utf8"));
const catalogIds = new Set((catalog.plugins || []).map((p) => p.id));

const isText = (p) => /\.(?:sh|bash|py|js|mjs|md|qml|lua|json|jsonc|toml|ya?ml|desktop|service)$/i.test(p) || !p.includes(".");
const result = compat.checkRepositoryReadiness({
  treeEntries,
  manifest,
  manifestPath: "manifest.json",
  qmlFiles: files.filter((p) => p.endsWith(".qml") && !compat.isExcludedCompatQmlPath(p, new Set(Object.values(manifest.entryPoints)))).map((path) => ({ path, content: read(path) })),
  textFiles: files.filter(isText).filter((p) => !p.startsWith("tests/")).map((path) => ({ path, content: read(path) })),
  catalogIds,
});
const checks = Array.isArray(result) ? result : result.checks || [];
for (const c of checks) console.log(`${c.severity.toUpperCase().padEnd(7)} ${c.id}: ${c.title}${c.detail ? " -- " + c.detail : ""}`);
// The preview screenshot is optional and has to be captured on a real Omarchy desktop; it is reported, not failed.
const bad = checks.filter((c) => (c.severity === "error" || c.severity === "warning") && c.id !== "repo-preview-optional");
console.log(`${checks.length} checks reported, ${bad.length} errors/warnings; plugin id "${manifest.id}" ${catalogIds.has(manifest.id) ? "ALREADY LISTED" : "is unused in the catalog"}`);
process.exit(bad.length ? 1 : 0);
