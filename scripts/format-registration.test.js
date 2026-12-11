import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

const root = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const read = (rel) => fs.readFileSync(path.join(root, rel), "utf8");

const PACKAGE_RELEASE = "scripts/package-release.js";
const INFO_PLIST = "macos/Runner/Info.plist";
const METAINFO = "run.rosie.dacx.metainfo.xml";
const DESKTOP_FILES = ["linux/packaging/dacx.desktop", "flatpak/run.rosie.dacx.desktop"];

const MIME_BY_EXTENSION = {
  mp3: ["audio/mpeg"],
  flac: ["audio/flac"],
  wav: ["audio/wav", "audio/x-wav"],
  ogg: ["audio/ogg"],
  aac: ["audio/aac"],
  m4a: ["audio/x-m4a"],
  wma: ["audio/x-ms-wma"],
  opus: ["audio/opus"],
  ape: ["audio/x-ape"],
  alac: ["audio/alac"],
  aiff: ["audio/aiff"],
  aif: ["audio/x-aiff"],
  wv: ["audio/x-wavpack"],
  mpc: ["audio/x-musepack"],
  m4b: ["audio/x-m4b"],
  oga: ["audio/ogg"],
  mka: ["audio/x-matroska"],
  ac3: ["audio/ac3"],
  eac3: ["audio/eac3"],
  dts: ["audio/vnd.dts"],
  amr: ["audio/amr"],
  weba: ["audio/webm"],
  mp4: ["video/mp4"],
  mkv: ["video/x-matroska"],
  avi: ["video/x-msvideo"],
  webm: ["video/webm"],
  mov: ["video/quicktime"],
  wmv: ["video/x-ms-wmv"],
  flv: ["video/x-flv"],
  m4v: ["video/x-m4v"],
  ts: ["video/mp2t"],
  m2ts: ["video/mp2t"],
  mts: ["video/mp2t"],
  mpg: ["video/mpeg"],
  mpeg: ["video/mpeg"],
  vob: ["video/mpeg"],
  ogv: ["video/ogg"],
  "3gp": ["video/3gpp"],
  f4v: ["video/x-f4v"],
  m3u8: ["application/vnd.apple.mpegurl"],
  m3u: ["audio/x-mpegurl", "audio/mpegurl"],
  pls: ["audio/x-scpls", "application/pls+xml"],
};

function dartSet(source, name) {
  const match = source.match(new RegExp(`static const ${name} = \\{([^}]*)\\}`));
  assert.ok(match, `Dart set ${name} not found`);
  return [...match[1].matchAll(/'([^']+)'/g)].map((m) => m[1]);
}

function packageReleaseExtensions(source) {
  const listed = new Set();
  for (const name of ["AUDIO_EXTENSIONS", "VIDEO_EXTENSIONS", "PLAYLIST_EXTENSIONS"]) {
    const match = source.match(new RegExp(`const ${name} = \\[([^\\]]*)\\]`));
    assert.ok(match, `${name} not found in package-release.js`);
    for (const m of match[1].matchAll(/"([^"]+)"/g)) listed.add(m[1]);
  }
  return listed;
}

function plistExtensions(source) {
  const listed = new Set();
  const groups = source.matchAll(/<key>public\.filename-extension<\/key>\s*<array>([\s\S]*?)<\/array>/g);
  for (const group of groups) {
    for (const m of group[1].matchAll(/<string>([^<]*)<\/string>/g)) listed.add(m[1]);
  }
  return listed;
}

function desktopMimes(rel) {
  const match = read(rel).match(/^MimeType=(.*)$/m);
  assert.ok(match, `${rel} has no MimeType line`);
  return new Set(match[1].split(";").map((s) => s.trim()).filter(Boolean));
}

const playerPathUtils = read("lib/playback/player_path_utils.dart");
const m3uPlaylist = read("lib/playback/m3u_playlist.dart");
const playbackExtensions = [
  ...new Set([
    ...dartSet(playerPathUtils, "audioExtensions"),
    ...dartSet(playerPathUtils, "videoExtensions"),
    ...dartSet(m3uPlaylist, "extensions"),
  ]),
];

test("every playback extension has a MIME type in the test table", () => {
  const unmapped = playbackExtensions.filter((ext) => !Object.hasOwn(MIME_BY_EXTENSION, ext));
  assert.deepEqual(unmapped, []);
});

test("every playback extension is in the package-release.js extension lists", () => {
  const listed = packageReleaseExtensions(read(PACKAGE_RELEASE));
  assert.deepEqual(playbackExtensions.filter((ext) => !listed.has(ext)), []);
});

test("every playback extension is in an Info.plist filename-extension array", () => {
  const listed = plistExtensions(read(INFO_PLIST));
  assert.deepEqual(playbackExtensions.filter((ext) => !listed.has(ext)), []);
});

test("Info.plist passes plutil -lint", { skip: process.platform !== "darwin" && "plutil is macOS only" }, () => {
  execFileSync("plutil", ["-lint", path.join(root, INFO_PLIST)], { stdio: "pipe" });
});

for (const rel of DESKTOP_FILES) {
  test(`${rel} declares the MIME type of every playback extension`, () => {
    const mimes = desktopMimes(rel);
    const missing = playbackExtensions
      .filter((ext) => Object.hasOwn(MIME_BY_EXTENSION, ext))
      .flatMap((ext) => MIME_BY_EXTENSION[ext])
      .filter((mime) => !mimes.has(mime));
    assert.deepEqual([...new Set(missing)], []);
  });
}

test("the two .desktop MimeType lists are identical", () => {
  const [linux, flatpak] = DESKTOP_FILES.map(desktopMimes);
  assert.deepEqual([...linux].sort(), [...flatpak].sort());
});

test("the metainfo does not mention deb or rpm", () => {
  assert.equal(/\b(?:deb|rpm)\b/i.test(read(METAINFO)), false);
});
