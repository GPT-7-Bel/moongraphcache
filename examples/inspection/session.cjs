const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const app = require("../../_build/js/release/build/examples/inspection/inspection.js");

function session(mode, file) {
  if (mode === "save") {
    const { visible, snapshot } = JSON.parse(app.finish_shift());
    fs.writeFileSync(file, snapshot, { flag: "wx" });
    return visible.inspection;
  }
  if (mode === "open") {
    const saved = JSON.parse(app.read_offline(fs.readFileSync(file, "utf8")));
    if (!saved) throw new Error("Invalid inspection snapshot");
    return saved.inspection;
  }
  throw new Error("Expected save or open");
}

function demonstration() {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), "inspection-"));
  const file = path.join(directory, "shift.json");
  const run = mode => JSON.parse(execFileSync(process.execPath, [__filename, mode, file], { encoding: "utf8" }));
  try {
    const pending = run("save");
    const offline = run("open");
    assert.deepEqual(pending, { __typename: "Inspection", siteCode: "B-12", status: "under review", reading: 24 });
    assert.deepEqual(offline, { ...pending, status: "recorded" });
    console.log("Before exit:", pending);
    console.log("Reopened offline:", offline);
  } finally {
    fs.rmSync(file, { force: true });
    fs.rmdirSync(directory);
  }
}

if (process.argv.length === 2) {
  demonstration();
} else if (process.argv.length === 4) {
  console.log(JSON.stringify(session(process.argv[2], process.argv[3])));
} else {
  throw new Error("Usage: node session.cjs [save|open snapshot-file]");
}
