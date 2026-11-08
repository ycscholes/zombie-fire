import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const scriptDir = fileURLToPath(new URL(".", import.meta.url));
const manifest = readFileSync(join(scriptDir, "../src-tauri/Cargo.toml"), "utf8");
const buildScript = readFileSync(join(scriptDir, "build-macos.sh"), "utf8");
const features = manifest.split(/^\[features\]\s*$/m)[1]?.split(/^\[/m)[0] ?? "";
const defaults = features.match(/^default\s*=\s*\[([^\]]*)\]/m)?.[1] ?? "";

assert.match(defaults, /"custom-protocol"/, "release builds must load packaged frontend assets by default");
assert.match(features, /^custom-protocol\s*=\s*\[\s*"tauri\/custom-protocol"\s*\]/m);
const removeOldRelease = buildScript.indexOf('rm -rf "$APP_RELEASE_APP"');
const copyRelease = buildScript.indexOf('ditto "$APP_SOURCE" "$APP_RELEASE_APP"');
const signRelease = buildScript.indexOf('sign-macos.sh" "$APP_RELEASE_APP"');
assert.ok(removeOldRelease >= 0 && removeOldRelease < copyRelease, "the prior release app must be removed before copying the new bundle");
assert.ok(copyRelease >= 0 && copyRelease < signRelease, "the copied release app must be signed after ditto completes");
console.log("Release config test passed: the app enables Tauri's packaged custom protocol by default.");
