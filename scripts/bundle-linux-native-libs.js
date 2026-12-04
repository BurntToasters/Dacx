#!/usr/bin/env node
/**
 * Vendors libmpv (and non-system DT_NEEDED deps, including ayatana) into a
 * Flutter Linux bundle's lib/ directory so AppImage / tar / Flatpak can
 * start without a host libmpv.so.2.
 *
 * Retired DEB/RPM builders are dormant; every supported Linux artifact uses
 * the verified portable bundle.
 */
import fs from "node:fs";
import crypto from "node:crypto";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { resolveLibmpvFiles } from "./get-libmpv.js";

/** Host/driver/GTK stack — must come from the OS or Flatpak runtime. */
const SYSTEM_LIB_NAMES = new Set([
  "linux-vdso.so.1",
  "ld-linux-x86-64.so.2",
  "ld-linux-aarch64.so.1",
  "libc.so.6",
  "libm.so.6",
  "libdl.so.2",
  "libpthread.so.0",
  "librt.so.1",
  "libresolv.so.2",
  "libutil.so.1",
  "libanl.so.1",
  "libgcc_s.so.1",
  "libstdc++.so.6",
  "libglib-2.0.so.0",
  "libgobject-2.0.so.0",
  "libgio-2.0.so.0",
  "libgmodule-2.0.so.0",
  "libgthread-2.0.so.0",
  "libgtk-3.so.0",
  "libgdk-3.so.0",
  "libgdk_pixbuf-2.0.so.0",
  "libpango-1.0.so.0",
  "libpangocairo-1.0.so.0",
  "libpangoft2-1.0.so.0",
  "libcairo.so.2",
  "libcairo-gobject.so.2",
  "libatk-1.0.so.0",
  "libatk-bridge-2.0.so.0",
  "libatspi.so.0",
  "libepoxy.so.0",
  "libfontconfig.so.1",
  "libfreetype.so.6",
  "libharfbuzz.so.0",
  "libharfbuzz-subset.so.0",
  "libfribidi.so.0",
  "libpcre2-8.so.0",
  "libpcre2-16.so.0",
  "libpcre2-32.so.0",
  "libffi.so.8",
  "libmount.so.1",
  "libblkid.so.1",
  "libuuid.so.1",
  "libselinux.so.1",
  "libexpat.so.1",
  "libssl.so.3",
  "libcrypto.so.3",
  "libcurl.so.4",
  "libnghttp2.so.14",
  "libpsl.so.5",
  "libxml2.so.2",
  "libsqlite3.so.0",
  "libz.so.1",
  "liblzma.so.5",
  "libzstd.so.1",
  "liblz4.so.1",
  "libbrotlidec.so.1",
  "libbrotlicommon.so.1",
  "libdbus-1.so.0",
  "libdbus-1.so.3",
  "libgpg-error.so.0",
  "libgcrypt.so.20",
  "libgssapi_krb5.so.2",
  "libkrb5.so.3",
  "libk5crypto.so.3",
  "libcom_err.so.2",
  "libkeyutils.so.1",
  "libldap.so.2",
  "liblber.so.2",
  "libsasl2.so.2",
  "libssh.so.4",
  "libunistring.so.2",
  "libidn2.so.0",
  "libGL.so.1",
  "libEGL.so.1",
  "libGLdispatch.so.0",
  "libGLX.so.0",
  "libOpenGL.so.0",
  "libdrm.so.2",
  "libgbm.so.1",
  "libasound.so.2",
  "libpulse.so.0",
  "libpulse-simple.so.0",
  "libpipewire-0.3.so.0",
  "libwayland-client.so.0",
  "libwayland-cursor.so.0",
  "libwayland-egl.so.1",
  "libwayland-server.so.0",
  "libX11.so.6",
  "libX11-xcb.so.1",
  "libXext.so.6",
  "libXau.so.6",
  "libXdmcp.so.6",
  "libXcomposite.so.1",
  "libXcursor.so.1",
  "libXdamage.so.1",
  "libXfixes.so.3",
  "libXi.so.6",
  "libXinerama.so.1",
  "libXrandr.so.2",
  "libXrender.so.1",
  "libXss.so.1",
  "libXtst.so.6",
  "libxcb.so.1",
  "libxcb-dri2.so.0",
  "libxcb-dri3.so.0",
  "libxcb-present.so.0",
  "libxcb-sync.so.1",
  "libxcb-xfixes.so.0",
  "libxkbcommon.so.0",
  "libxkbcommon-x11.so.1",
  "libxkbfile.so.1",
  "libICE.so.6",
  "libSM.so.6",
  "libgraphite2.so.3",
  "libthai.so.0",
  "libdatrie.so.1",
  "libpng16.so.16",
  "libjpeg.so.8",
  "libpixman-1.so.0",
  "libudev.so.1",
  "libsystemd.so.0",
  "libcap.so.2",
  "libxcb-render.so.0",
  "libxcb-shm.so.0",
  "libxcb-shape.so.0",
  "libxcb-xkb.so.1",
  "libxcb-icccm.so.4",
  "libxcb-image.so.0",
  "libxcb-keysyms.so.1",
  "libxcb-render-util.so.0",
  "libxcb-util.so.1",
  "libxcb-cursor.so.0",
]);

const SYSTEM_LIB_PREFIXES = [
  "ld-linux",
  "linux-vdso",
  "libnss_",
  "libnvidia",
  "libcuda",
  "libharfbuzz",
  "libpcre2",
  "libffi.so",
  "libmount.so",
  "libblkid.so",
  "libselinux.so",
  "libfontconfig.so",
  "libfreetype.so",
  "libfribidi.so",
  "libssl.so",
  "libcrypto.so",
  "libcurl.so",
  "libxml2.so",
  "libsqlite3.so",
  "libdbus-1.so",
];

const REQUIRED_SONAMES = ["libmpv.so.2"];
export const LIBMPV_HEADER_NAMES = [
  "client",
  "render",
  "render_gl",
  "render_d3d11",
  "stream_cb",
];
export const LIBMPV_LEGAL_NAMES = [
  "DISTRIBUTION.md",
  "COPYING.LGPLv2.1",
  "Copyright",
  "THIRD-PARTY-NOTICES.txt",
];

function sha256(bytes) {
  return crypto.createHash("sha256").update(bytes).digest("hex");
}

function sha256File(filePath) {
  const hash = crypto.createHash("sha256");
  const buffer = Buffer.allocUnsafe(1024 * 1024);
  const fd = fs.openSync(filePath, "r");
  try {
    let bytesRead = 0;
    while ((bytesRead = fs.readSync(fd, buffer, 0, buffer.length, null)) > 0) {
      hash.update(buffer.subarray(0, bytesRead));
    }
  } finally {
    fs.closeSync(fd);
  }
  return hash.digest("hex");
}

export function isSystemLib(soname) {
  const base = path.basename(String(soname || "").trim());
  if (!base) return true;
  if (SYSTEM_LIB_NAMES.has(base)) return true;
  return SYSTEM_LIB_PREFIXES.some((prefix) => base.startsWith(prefix));
}

export function parseLddOutput(text) {
  const deps = [];
  for (const raw of String(text || "").split("\n")) {
    const line = raw.trim();
    if (!line) continue;
    if (line.includes("linux-vdso")) continue;
    const notFound = line.match(/^(\S+)\s+=>\s+not found$/);
    if (notFound) {
      deps.push({ soname: notFound[1], resolved: null });
      continue;
    }
    const mapped = line.match(/^(\S+)\s+=>\s+(\S+)\s+\(/);
    if (mapped) {
      deps.push({ soname: mapped[1], resolved: mapped[2] });
      continue;
    }
    const loader = line.match(/^(\/\S+)\s+\(/);
    if (loader) {
      deps.push({
        soname: path.basename(loader[1]),
        resolved: loader[1],
      });
    }
  }
  return deps;
}

export function collectCopyPlan({
  seeds,
  existingNames = [],
  ldd,
} = {}) {
  if (typeof ldd !== "function") {
    throw new Error("collectCopyPlan requires an ldd(file) function");
  }
  const seen = new Set(
    existingNames.map((name) => path.basename(String(name))),
  );
  const toCopy = [];
  const missing = [];
  const queue = [...(seeds || [])];

  while (queue.length > 0) {
    const file = queue.pop();
    const deps = parseLddOutput(ldd(file));
    for (const dep of deps) {
      if (isSystemLib(dep.soname)) continue;
      if (seen.has(dep.soname)) continue;
      if (!dep.resolved) {
        missing.push(dep.soname);
        seen.add(dep.soname);
        continue;
      }
      seen.add(dep.soname);
      toCopy.push({ soname: dep.soname, source: dep.resolved });
      queue.push(dep.resolved);
    }
  }

  return { toCopy, missing };
}

export function assertLibmpvVendored({ existingNames = [], toCopy = [] } = {}) {
  const names = new Set([
    ...existingNames.map((name) => path.basename(String(name))),
    ...toCopy.map((entry) => entry.soname),
  ]);
  const hasMpv = REQUIRED_SONAMES.some((name) => names.has(name));
  if (!hasMpv) {
    throw new Error(
      "Portable Linux packages need the verified libmpv.so.2 in bundle/lib. " +
        "Run the Linux build again so the pinned libmpv source is staged.",
    );
  }
}

function assertRegularFile(filePath, description) {
  let stat;
  try {
    stat = fs.lstatSync(filePath);
  } catch {
    throw new Error(`Verified libmpv ${description} is missing: ${filePath}`);
  }
  if (!stat.isFile() || stat.isSymbolicLink() || stat.size <= 0) {
    throw new Error(`Verified libmpv ${description} is not a non-empty regular file: ${filePath}`);
  }
}

function readVerifiedSource(resolved) {
  if (!resolved || resolved.target !== "linux-x64") {
    throw new Error("Portable Linux packaging requires resolveLibmpvFiles('linux-x64').");
  }
  const requiredPaths = new Map([
    ["libmpv.so.2", resolved.libraryPath],
    ...LIBMPV_HEADER_NAMES.map((name) => [
      `include/mpv/${name}.h`,
      resolved.headers?.[name],
    ]),
    ...LIBMPV_LEGAL_NAMES.map((name) => [name, resolved.notices?.[name]]),
  ]);
  for (const [name, filePath] of requiredPaths) {
    if (typeof filePath !== "string" || filePath.length === 0) {
      throw new Error(`Verified libmpv resolver omitted required file ${name}.`);
    }
    assertRegularFile(filePath, name);
  }
  assertRegularFile(resolved.sourceReportPath, "source report");
  assertRegularFile(resolved.receiptPath, "source receipt");

  const reportBytes = fs.readFileSync(resolved.sourceReportPath);
  const reportDigest = sha256(reportBytes);
  if (reportDigest !== resolved.reportSha256) {
    throw new Error("Verified libmpv source report no longer matches its pinned SHA-256.");
  }
  const receiptBytes = fs.readFileSync(resolved.receiptPath);
  let receipt;
  try {
    receipt = JSON.parse(receiptBytes.toString("utf8"));
  } catch (error) {
    throw new Error(`Verified libmpv source receipt is invalid JSON: ${error.message}`);
  }
  if (
    receipt.schema !== "dacx.libmpv.source-receipt.v1" ||
    receipt.target !== "linux-x64" ||
    receipt.version !== resolved.version ||
    receipt.commit !== resolved.commit ||
    receipt.report_sha256 !== reportDigest ||
    receipt.archive_sha256 !== resolved.archiveSha256
  ) {
    throw new Error("Verified libmpv source receipt does not match the resolved linux-x64 source.");
  }
  for (const [name, filePath] of requiredPaths) {
    if (typeof receipt.files?.[name] !== "string" ||
        !/^[a-f0-9]{64}$/u.test(receipt.files[name])) {
      throw new Error(`Verified libmpv receipt has no valid digest for ${name}.`);
    }
    if (sha256File(filePath) !== receipt.files[name]) {
      throw new Error(`Verified libmpv source file differs from its receipt: ${name}.`);
    }
  }
  return { requiredPaths, reportBytes, receiptBytes, receipt };
}

/** Validate a resolved Linux source before creating or replacing a stage. */
export function verifyResolvedLinuxLibmpv(resolved) {
  return readVerifiedSource(resolved);
}

/** Stage the resolver's verified libmpv, headers, receipt, and licenses. */
export function stageResolvedLinuxLibmpv(destinationRoot, resolved) {
  const source = readVerifiedSource(resolved);
  const libraryPath = path.join(destinationRoot, "lib", "libmpv.so.2");
  const provenanceRoot = path.join(destinationRoot, "share", "doc", "dacx", "libmpv");
  fs.mkdirSync(path.dirname(libraryPath), { recursive: true });
  fs.mkdirSync(provenanceRoot, { recursive: true });
  fs.copyFileSync(resolved.libraryPath, libraryPath);
  fs.chmodSync(libraryPath, 0o755);

  for (const name of LIBMPV_HEADER_NAMES) {
    const sourcePath = resolved.headers[name];
    const includeDestinations = [
      path.join(destinationRoot, "include", "mpv", `${name}.h`),
      path.join(provenanceRoot, "include", "mpv", `${name}.h`),
    ];
    for (const destination of includeDestinations) {
      fs.mkdirSync(path.dirname(destination), { recursive: true });
      fs.copyFileSync(sourcePath, destination);
    }
  }
  for (const name of LIBMPV_LEGAL_NAMES) {
    fs.copyFileSync(resolved.notices[name], path.join(provenanceRoot, name));
  }
  fs.writeFileSync(path.join(provenanceRoot, "source-report.json"), source.reportBytes);
  fs.writeFileSync(path.join(provenanceRoot, "source-receipt.json"), source.receiptBytes);

  if (sha256File(libraryPath) !== source.receipt.files["libmpv.so.2"]) {
    throw new Error("Staged libmpv.so.2 differs from the verified source receipt.");
  }
  return {
    target: resolved.target,
    version: resolved.version,
    libraryPath,
    provenanceRoot,
    receipt: source.receipt,
  };
}

function assertBuildUsesResolvedLibmpv(bundleDir, resolved) {
  const verified = readVerifiedSource(resolved);
  const buildLibrary = path.join(bundleDir, "lib", "libmpv.so.2");
  const provenanceRoot = path.join(bundleDir, "share", "doc", "dacx", "libmpv");
  const buildReceiptPath = path.join(provenanceRoot, "source-receipt.json");
  const buildReportPath = path.join(provenanceRoot, "source-report.json");
  assertRegularFile(buildLibrary, "built bundle library");
  assertRegularFile(buildReceiptPath, "built bundle source receipt");
  assertRegularFile(buildReportPath, "built bundle source report");
  let buildReceipt;
  const buildReceiptBytes = fs.readFileSync(buildReceiptPath);
  try {
    buildReceipt = JSON.parse(buildReceiptBytes.toString("utf8"));
  } catch (error) {
    throw new Error(`Built bundle libmpv receipt is invalid JSON: ${error.message}`);
  }
  if (
    buildReceipt.target !== resolved.target ||
    buildReceipt.version !== resolved.version ||
    buildReceipt.commit !== resolved.commit ||
    buildReceipt.report_sha256 !== resolved.reportSha256 ||
    buildReceipt.archive_sha256 !== resolved.archiveSha256 ||
    sha256(buildReceiptBytes) !== sha256(verified.receiptBytes) ||
    sha256(fs.readFileSync(buildReportPath)) !== resolved.reportSha256 ||
    sha256File(buildLibrary) !== verified.receipt.files["libmpv.so.2"]
  ) {
    throw new Error(
      "Linux build bundle was compiled or staged with a different libmpv pin. " +
        "Rebuild with the current verified linux-x64 source before packaging.",
    );
  }
  for (const [name, expectedDigest] of Object.entries(verified.receipt.files)) {
    if (buildReceipt.files?.[name] !== expectedDigest) {
      throw new Error(`Linux build bundle receipt differs from the pinned source: ${name}. Rebuild before packaging.`);
    }
    let stagedPath;
    if (name === "libmpv.so.2") {
      stagedPath = buildLibrary;
    } else if (name.startsWith("include/mpv/")) {
      stagedPath = path.join(provenanceRoot, ...name.split("/"));
    } else {
      stagedPath = path.join(provenanceRoot, name);
    }
    assertRegularFile(stagedPath, `built bundle ${name}`);
    if (sha256File(stagedPath) !== expectedDigest) {
      throw new Error(`Linux build bundle libmpv file differs from its pin: ${name}. Rebuild before packaging.`);
    }
  }
}

export function defaultLdd(file) {
  const result = spawnSync("ldd", [file], {
    encoding: "utf8",
    windowsHide: true,
  });
  if (result.error) {
    throw new Error(`ldd failed to start: ${result.error.message}`);
  }
  if (result.status !== 0) {
    throw new Error(
      `ldd ${file} failed: ${(result.stderr || result.stdout || "").trim()}`,
    );
  }
  return result.stdout || "";
}

function listSharedObjects(libDir) {
  if (!fs.existsSync(libDir)) return [];
  return fs
    .readdirSync(libDir)
    .filter((name) => name.includes(".so"))
    .map((name) => path.join(libDir, name));
}

function copyLibrary(source, destPath) {
  const real = fs.realpathSync(source);
  fs.copyFileSync(real, destPath);
  fs.chmodSync(destPath, 0o755);
}

export function ensureOriginRpath(file, { patchelf } = {}) {
  const run =
    patchelf ||
    ((args) =>
      spawnSync("patchelf", args, { encoding: "utf8", windowsHide: true }));
  const printed = run(["--print-rpath", file]);
  if (printed.status !== 0) {
    throw new Error(
      `patchelf --print-rpath ${file} failed: ${(printed.stderr || "").trim()}`,
    );
  }
  const current = (printed.stdout || "").trim();
  // Flutter plugin targets can carry absolute build-tree paths ahead of
  // `$ORIGIN`, e.g. `.../dacx-libmpv/lib:$ORIGIN`. Retaining those paths makes
  // a packaged app load the build cache when it exists and fall back to the
  // host only when it does not. Every shared library in the portable bundle
  // has its runtime dependencies beside it, so use only the relocatable path.
  const next = "$ORIGIN";
  if (current === next) return current;
  const set = run(["--set-rpath", next, file]);
  if (set.status !== 0) {
    throw new Error(
      `patchelf --set-rpath ${file} failed: ${(set.stderr || "").trim()}`,
    );
  }
  return next;
}

export function ensureBinaryRpath(binary, { patchelf } = {}) {
  const run =
    patchelf ||
    ((args) =>
      spawnSync("patchelf", args, { encoding: "utf8", windowsHide: true }));
  const printed = run(["--print-rpath", binary]);
  if (printed.status !== 0) {
    throw new Error(
      `patchelf --print-rpath ${binary} failed: ${(printed.stderr || "").trim()}`,
    );
  }
  const current = (printed.stdout || "").trim();
  if (current.split(":").includes("$ORIGIN/lib")) return current;
  const next = current ? `${current}:$ORIGIN/lib` : "$ORIGIN/lib";
  const set = run(["--set-rpath", next, binary]);
  if (set.status !== 0) {
    throw new Error(
      `patchelf --set-rpath ${binary} failed: ${(set.stderr || "").trim()}`,
    );
  }
  return next;
}

export function ensureBinaryLibRpath(binary, { patchelf } = {}) {
  const run =
    patchelf ||
    ((args) =>
      spawnSync("patchelf", args, { encoding: "utf8", windowsHide: true }));
  const printed = run(["--print-rpath", binary]);
  if (printed.status !== 0) {
    throw new Error(
      `patchelf --print-rpath ${binary} failed: ${(printed.stderr || "").trim()}`,
    );
  }
  const current = (printed.stdout || "").trim();
  const parts = current ? current.split(":") : [];
  if (parts.includes("$ORIGIN/lib") || parts.includes("$ORIGIN/$ORIGIN/lib")) {
    return current;
  }
  const next = current ? `${current}:$ORIGIN/lib` : "$ORIGIN/lib";
  const set = run(["--set-rpath", next, binary]);
  if (set.status !== 0) {
    throw new Error(
      `patchelf --set-rpath ${binary} failed: ${(set.stderr || "").trim()}`,
    );
  }
  return next;
}

/**
 * Copy the current verified libmpv source and non-system DT_NEEDED deps into
 * [bundleDir]/lib. Preserve the provider bytes and receipt; set `$ORIGIN`
 * RPATHs on the runner and other vendored consumers only.
 */
export async function vendorLinuxNativeLibs(
  bundleDir,
  {
    ldd = defaultLdd,
    patchelf,
    skipPatchelf = false,
    log = console.log,
    resolveLibmpvFiles: resolve = resolveLibmpvFiles,
  } = {},
) {
  const libDir = path.join(bundleDir, "lib");
  const binary = path.join(bundleDir, "dacx");
  if (!fs.existsSync(libDir) || !fs.existsSync(binary)) {
    throw new Error(
      `Linux bundle is missing dacx or lib/: ${bundleDir}`,
    );
  }

  const resolved = await resolve("linux-x64");
  assertBuildUsesResolvedLibmpv(bundleDir, resolved);
  stageResolvedLinuxLibmpv(bundleDir, resolved);

  const existingNames = fs.readdirSync(libDir);
  const seeds = [binary, ...listSharedObjects(libDir)];
  const plan = collectCopyPlan({
    seeds,
    existingNames,
    ldd,
  });
  assertLibmpvVendored({ existingNames, toCopy: plan.toCopy });
  if (plan.missing.length > 0) {
    throw new Error(
      `Cannot vendor Linux native libs; ldd reported missing: ${plan.missing.join(", ")}`,
    );
  }

  const copied = [];
  for (const entry of plan.toCopy) {
    const dest = path.join(libDir, entry.soname);
    copyLibrary(entry.source, dest);
    copied.push(entry.soname);
  }

  if (!skipPatchelf) {
    for (const file of listSharedObjects(libDir)) {
      if (["libmpv.so", "libmpv.so.2"].includes(path.basename(file))) continue;
      ensureOriginRpath(file, { patchelf });
    }
    ensureBinaryRpath(binary, { patchelf });
  }

  // libmpv is hash-pinned in the builder receipt. RPATH edits mutate ELF bytes,
  // so leave it intact and recheck the exact provider after all bundle edits.
  assertBuildUsesResolvedLibmpv(bundleDir, resolved);

  if (typeof log === "function") {
    log(
      `  ✓ Staged verified libmpv ${resolved.version} and ${copied.length} native librar${copied.length === 1 ? "y" : "ies"} into ${path.basename(bundleDir)}/lib`,
    );
  }
  return {
    copied,
    libDir,
    version: resolved.version,
    target: resolved.target,
    receiptPath: path.join(bundleDir, "share", "doc", "dacx", "libmpv", "source-receipt.json"),
  };
}
