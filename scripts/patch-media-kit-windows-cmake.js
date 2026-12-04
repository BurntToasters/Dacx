#!/usr/bin/env node

/**
 * Patches the repo-local media_kit_libs_windows_video CMake for newer CMake/VS toolchains.
 *
 * Why:
 * - ANGLE is still distributed as .7z and needs 7-Zip extraction on Windows.
 * - CMP0175 requires POST_BUILD in CMake 3.31+ custom target commands.
 *
 * This script is safe to run repeatedly.
 */

import fs from "fs";
import path from "path";
import { fileURLToPath } from "url";

const root = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const cmakePath = path.join(
  root,
  "libs",
  "windows",
  "media_kit_libs_windows_video",
  "windows",
  "CMakeLists.txt",
);

function patchCmakeFile(filePath) {
  if (!fs.existsSync(filePath)) {
    console.warn(
      "Repo-local media_kit_libs_windows_video CMakeLists.txt is missing.",
    );
    return false;
  }

  const original = fs.readFileSync(filePath, "utf8");
  const eol = original.includes("\r\n") ? "\r\n" : "\n";
  let text = original;

  if (!text.includes("cmake_policy(SET CMP0175")) {
    text = text.replace(
      `cmake_minimum_required(VERSION 3.14)${eol}`,
      `cmake_minimum_required(VERSION 3.14)${eol}cmake_policy(SET CMP0175 NEW)${eol}`,
    );
  }

  text = text.replace(
    /(TARGET\s+"\$\{PROJECT_NAME\}_ANGLE_EXTRACT"\r?\n)(\s+)(COMMAND)/,
    `$1$2POST_BUILD${eol}$2$3`,
  );

  const angleOld =
    'COMMAND "${CMAKE_COMMAND}" -E tar xzf "\\"${ANGLE_ARCHIVE}\\""';
  const angleNew =
    'COMMAND cmd /c "where 7z >nul 2>nul && (7z x -y \\"${ANGLE_ARCHIVE}\\") || (\\"${CMAKE_COMMAND}\\" -E tar xzf \\"${ANGLE_ARCHIVE}\\")"';
  text = text.replace(angleOld, angleNew);

  if (text === original) {
    console.log("media_kit CMake patch: already up-to-date.");
    return true;
  }

  fs.writeFileSync(filePath, text, "utf8");
  console.log(`media_kit CMake patch applied: ${path.relative(root, filePath)}`);
  return true;
}

patchCmakeFile(cmakePath);
