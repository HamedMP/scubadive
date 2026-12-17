// The Mac uses its own checkout. Sync reviewed sources before running.
// Always select one dedicated simulator, never "booted" or a physical phone.
import {spawnSync} from "node:child_process";
import assert from "node:assert/strict";

const {MAC,HERDR,SCUBA_DIR,SIMULATOR} = process.env;
assert.match(MAC,/^[a-z0-9][a-z0-9.@_-]+$/i);
for (const path of [HERDR,SCUBA_DIR]) assert.match(path,/^\/[a-z0-9._/-]+$/i);
assert.match(SIMULATOR,/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i);

function run(name, command, args, input) {
  console.log("\nRunning",name);
  const result = spawnSync(command,args,{
    input, stdio: [input ? "pipe":"ignore","inherit","inherit"], timeout:600000,
  });
  if (result.error) throw result.error;
  if (result.status !== 0) throw Error(name+" failed");
}
run("browser build","pnpm",["build"]);
run("Rust discard host","cargo",["build","--locked"]);
const tests = [
  ["Mobile browser → desktop browser", "browser"],
  ["Mobile browser → Mac menu", "web-menu"],
  ["iPhone simulator → Mac menu"],
  ["iPhone simulator → desktop browser", "ios-display"],
];
for (const [name,script] of tests) {
  if (script) run(name,process.execPath,["tests/"+script+".mjs","--preview"]);
  else run(name,"ssh",["-T","-o","BatchMode=yes",MAC,HERDR,"exec","--timeout","540","-i","/bin/bash"],
    `set -euo pipefail
cd ${SCUBA_DIR}
xcrun simctl list devices booted | grep -Fq '(${SIMULATOR})'
./tests/ios-smoke.sh ${SIMULATOR}
`);
  console.log("PASS",name);
}
