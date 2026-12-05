// Patch T3's packaged app: give Codex the thread cwd, and add a Neovim "Open in" editor for local and remote threads.
// Each edit is anchored on text that must occur exactly once, so a changed release fails the build.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { copyFileSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { basename, join } from "node:path";

const asar = createRequire(import.meta.url)(process.argv[2]);
const archive = join(process.argv[3], "app.asar");
const work = mkdtempSync(join(tmpdir(), "t3-patch-"));
const stage = join(work, "app");
const packed = join(work, "app.asar");
const files = (archive) => asar.listPackage(archive).map((path) => path.slice(1)).sort();
const unpackedFiles = (archive) => files(archive).filter((path) => {
  const entry = asar.statFile(archive, path);
  return entry.unpacked && !entry.files;
});
const archived = files(archive);
const unpacked = unpackedFiles(archive);

asar.extractAll(archive, stage);
const read = (path) => readFileSync(join(stage, path), "utf8");
const one = (what, paths) => {
  assert.equal(paths.length, 1, `${what}: expected one file, found ${paths.length}; review this T3 release.`);
  return paths[0];
};
const patched = new Set();
/** Replaces the single match of `anchor` (string or RegExp) in `path` with `replace(match)`. */
const edit = (path, anchor, replace) => {
  const source = read(path);
  const count = typeof anchor === "string"
    ? source.split(anchor).length - 1
    : (source.match(new RegExp(anchor, "g")) ?? []).length;
  assert.equal(count, 1, `${path}: ${anchor} matched ${count} times; review this T3 release.`);
  writeFileSync(join(stage, path), source.replace(anchor, replace));
  patched.add(path);
};

const serverChunks = archived.filter((path) => /^apps\/server\/dist\/[^/]+\.mjs$/.test(path));
/** Finds the server chunk holding `anchor`; releases move code between chunks. */
const serverWith = (what, anchor) => one(what, serverChunks.filter((path) => read(path).includes(anchor)));
const assets = archived.filter((path) => /^apps\/server\/dist\/client\/assets\/[^/]+\.js$/.test(path));

// Give Codex's launcher the thread cwd so the configured direnv wrapper works.
const codexLaunch = `\t\tconst command = yield* makeCodexAppServerSpawnCommand({
\t\t\tcommand: input.settings.binaryPath || "codex",
\t\t\targs: codexAppServerArgs(resolveCodexLaunchArgs(input.settings.launchArgs, input.environment)),
\t\t\tenv: environment,
\t\t\tthreadId: input.threadId
\t\t}).pipe(provideService(AgentScope, agentScope));`;
edit(serverWith("Codex launcher", codexLaunch), codexLaunch, (launch) => launch.replace(
  "\t\t\tenv: environment,",
  "\t\t\t...(input.runtimePolicy.cwd == null ? {} : { cwd: input.runtimePolicy.cwd }),\n\t\t\tenv: environment,",
));

const backgroundFetchConfigKey = "t3code.backgroundFetch";

const statusUpstreamRefresh = `\tconst refreshStatusUpstreamIfStale = fn("refreshStatusUpstreamIfStale")(function* (cwd, knownHeadRef) {
\t\tif (isZero(yield* automaticFetchInterval)) return void 0;`;
edit(serverWith("Background Git status fetch", statusUpstreamRefresh), statusUpstreamRefresh, (header) => `${header}
\t\tconst backgroundFetch = yield* executeGit("GitVcsDriver.refreshStatusUpstreamIfStale.backgroundFetch", cwd, [
\t\t\t"config",
\t\t\t"--local",
\t\t\t"--type=bool",
\t\t\t"--get",
\t\t\t${JSON.stringify(backgroundFetchConfigKey)}
\t\t], { allowNonZeroExit: true });
\t\tif (backgroundFetch.exitCode === 0 && backgroundFetch.stdout.trim() === "false") return void 0;`);

const storageCleanupDefaultBranch = `\t\t\t\t\t\tconst defaultBranchKey = \`\${repositoryCwd}\\0\${remote}\`;`;
const storageCleanupChunk = serverWith("Storage cleanup Git fetch", storageCleanupDefaultBranch);
edit(storageCleanupChunk, storageCleanupDefaultBranch, (block) => `\t\t\t\t\t\tconst backgroundFetch = yield* git.execute({
\t\t\t\t\t\t\toperation: "StorageCleanup.backgroundFetch",
\t\t\t\t\t\t\tcwd: repositoryCwd,
\t\t\t\t\t\t\targs: ["config", "--local", "--type=bool", "--get", ${JSON.stringify(backgroundFetchConfigKey)}],
\t\t\t\t\t\t\tallowNonZeroExit: true
\t\t\t\t\t\t});
\t\t\t\t\t\tif (backgroundFetch.exitCode === 0 && backgroundFetch.stdout.trim() === "false") return keep("background Git fetch is disabled for this repository");
${block}`);

// Add a Neovim editor that runs `t3-neovim` from PATH; the server, web client and desktop each bundle the editor list.
// Its remoteScheme lets remote threads open `t3-neovim://vscode-remote/ssh-remote+<dest><path>`, which `t3-neovim` handles;
// the desktop's copy of the list decides which remote schemes it will open.
const neovim = JSON.stringify({
  id: "neovim", label: "Neovim", commands: ["t3-neovim"], launchStyle: "goto", remoteScheme: "t3-neovim",
});
const serverFileManager = '\t{\n\t\tid: "file-manager",';
edit(serverWith("Server editor list", serverFileManager), serverFileManager, (entry) => `${neovim},\n${entry}`);
const fileManager = "{id:`file-manager`,label:`File Manager`,commands:null,launchStyle:`direct-path`}";
edit(one("Client editor list", assets.filter((path) => read(path).includes(fileManager))), fileManager, (entry) => `${neovim},${entry}`);
const desktopFileManager = '\t\t{\n\t\t\tid: "file-manager",';
const desktopChunks = archived.filter((path) => /^apps\/desktop\/dist-electron\/[^/]+\.cjs$/.test(path));
const desktopList = one("Desktop editor list", desktopChunks.filter((path) => read(path).includes(desktopFileManager)));
edit(desktopList, desktopFileManager, (entry) => `${neovim},\n${entry}`);

// Neovim's logo in flat colors (gradients would need unique SVG ids), built with the chunk's own JSX runtime.
const neovimIconPaths = [
  { fill: "#1384CF", d: "M0 155.57 155-1v728L0 572.24Z" },
  { fill: "#55963B", d: "M598.94 156.98 442-1l3.18 728L600 572.22Z" },
  { fill: "#66AC45", d: "M154.99 0 558 615.19 445.22 728 42 114.17Z" },
  { fill: "#000", fillOpacity: 0.13, d: "M155 283.83l-.21 24.17L31 124.71 42.46 113Z" },
];
const icons = one("Icons chunk", assets.filter((path) => /\/Icons-[^/]+\.js$/.test(path)));
const runtimes = new Set([...read(icons).matchAll(/\(0,([\w$]+)\.jsxs?\)\(`svg`/g)].map(([, runtime]) => runtime));
assert.equal(runtimes.size, 1, `${icons}: expected one JSX runtime, found ${[...runtimes]}; review this T3 release.`);
const [jsx] = runtimes;
const iconName = "$t3NeovimIcon";
const iconPaths = neovimIconPaths.map((path) => `(0,${jsx}.jsx)("path",${JSON.stringify(path)})`);
const icon = `${iconName}=e=>(0,${jsx}.jsxs)("svg",{...e,viewBox:"-64.5 -1 729 729",children:[${iconPaths}]})`;
edit(icons, "export{", (exports) => `var ${icon};${exports}${iconName},`);

// List Neovim after Zed in the "Open in" picker.
const zedOption = /\{Icon:[\w$]+,value:`zed`,kind:`brand`\}/;
const picker = one("Open-in picker", assets.filter((path) => zedOption.test(read(path))));
edit(picker, `}from"./${basename(icons)}"`, (from) => `,${iconName}${from}`);
edit(picker, zedOption, (option) => `${option},{Icon:${iconName},value:"neovim",kind:"brand"}`);

for (const path of patched) {
  execFileSync(process.execPath, ["--check", join(stage, path)], { stdio: "inherit" });
}

// Keep native libraries outside ASAR, exactly as upstream packaged them.
assert(unpacked.length && unpacked.every((path) => !/[{},*?[\]]/.test(path)));
await asar.createPackageWithOptions(stage, packed, {
  unpack: `{${unpacked.map((path) => `**/${path}`).join(",")}}`,
});
assert.deepEqual(files(packed), archived, "Archive paths changed.");
assert.deepEqual(unpackedFiles(packed), unpacked, "Unpacked layout changed.");
for (const path of archived) {
  if (!patched.has(path)) {
    assert.deepEqual(asar.statFile(packed, path).integrity, asar.statFile(archive, path).integrity, path);
  }
}
for (const path of unpacked) {
  assert.deepEqual(readFileSync(`${packed}.unpacked/${path}`), readFileSync(`${archive}.unpacked/${path}`), path);
}
copyFileSync(packed, archive);
console.log(`Patched ${[...patched].join(", ")}; preserved ${unpacked.length} unpacked files.`);
