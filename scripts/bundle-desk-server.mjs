// Packs a built desk-server checkout into one file for Desk.app, together with the licences of everything in it.
// Called by embed-backend.sh:
//   node bundle-desk-server.mjs <desk-server checkout> <out folder>
// Writes server.mjs, licenses/desk-server.txt, licenses/packages.txt and packages.json into <out folder>.

import fs from "node:fs";
import { createRequire } from "node:module";
import path from "node:path";

const [checkout, out] = process.argv.slice(2).map((folder) => fs.realpathSync(folder));
if (!checkout || !out) throw new Error("usage: bundle-desk-server.mjs <desk-server checkout> <out folder>");

// desk-server's lockfile pins esbuild through tsx, so this needs no package of its own.
const fromServer = createRequire(path.join(checkout, "package.json"));
const { build } = createRequire(fromServer.resolve("tsx/package.json"))("esbuild");

const result = await build({
  absWorkingDir: checkout,
  entryPoints: ["packages/server/dist/index.js"],
  outfile: path.join(out, "server.mjs"),
  bundle: true,
  platform: "node",
  format: "esm",
  target: "node24",
  // Native and optional: without it the server says that the speaker model is unavailable and goes on.
  external: ["sherpa-onnx-node"],
  // `ws` is CommonJS and asks for Node's own modules with `require`, which an ES module does not have.
  banner: { js: 'import { createRequire as deskCreateRequire } from "node:module"; const require = deskCreateRequire(import.meta.url);' },
  legalComments: "none", // the licences are in a file of their own
  metafile: true,
  logLevel: "warning",
});
if (result.warnings.length > 0) throw new Error("esbuild had warnings, see above");

const inputs = Object.keys(result.metafile.inputs);
// These start by themselves when they find that the main program is their own file, and in one file that is always so.
const program = inputs.find((file) => /\/dist\/(cli\/|companion\/(cli|headlessPair)\.)/.test(file));
if (program) throw new Error(`${program} is a program of its own and must not be part of the server`);

const licenceIn = (folder) => {
  const name = fs.readdirSync(folder).find((file) => /^(licen[cs]e|copying)(\.(md|txt))?$/i.test(file));
  if (!name) throw new Error(`no licence text in ${folder}`);
  return fs.readFileSync(path.join(folder, name), "utf8").trim();
};

const packages = new Map();
for (const file of inputs) {
  const match = /^(.*node_modules\/((?:@[^/]+\/)?[^/]+))\//.exec(file);
  if (!match) continue;
  const folder = path.join(checkout, match[1]);
  const { name, version, license } = JSON.parse(fs.readFileSync(path.join(folder, "package.json"), "utf8"));
  if (name !== match[2]) throw new Error(`${folder} says it is ${name}`);
  packages.set(`${name}@${version}`, { name, version, license, text: licenceIn(folder) });
}
if (packages.size === 0) throw new Error("found no packages in the server, so the licence list cannot be right");

const list = [...packages.values()].sort((a, b) => (a.name < b.name ? -1 : 1));
const rule = "-".repeat(72);
fs.mkdirSync(path.join(out, "licenses"));
fs.writeFileSync(path.join(out, "licenses/desk-server.txt"), `${licenceIn(checkout)}\n`);
fs.writeFileSync(
  path.join(out, "licenses/packages.txt"),
  `Desk Server contains these packages.\n\n${list.map((p) => `${rule}\n${p.name} ${p.version} (${p.license})\n${rule}\n\n${p.text}\n`).join("\n")}`
);
fs.writeFileSync(path.join(out, "packages.json"), JSON.stringify(list.map((p) => `${p.name} ${p.version}`)));
console.log(`[backend] Desk Server is one file with ${list.length} packages: ${list.map((p) => p.name).join(", ")}`);
