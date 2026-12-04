# This file is a part of media_kit (https://github.com/media-kit/media-kit).
#
# Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
# All rights reserved.
# Use of this source code is governed by MIT license that can be found in the LICENSE file.

cmake_minimum_required(VERSION 3.14)
if(POLICY CMP0175)
  cmake_policy(SET CMP0175 NEW)
endif()

# This option is read by the other packages which are part of package:media_kit.
option(MEDIA_KIT_LIBS_AVAILABLE "package:media_kit libraries are available." ON)

set(PROJECT_NAME "media_kit_libs_windows_video")
project(${PROJECT_NAME} LANGUAGES CXX)

# Deal with MSVC incompatiblity
add_compile_definitions(_DISABLE_CONSTEXPR_MUTEX_CONSTRUCTOR)

# ------------------------------------------------------------------------------
function(download_and_verify url md5 locationForArchive)
  # Check if the archive exists.
  if(EXISTS "${locationForArchive}")
    file(MD5 "${locationForArchive}" ARCHIVE_MD5)

    # If MD5 doesn't match, delete the archive to download again.
    if(NOT md5 STREQUAL ARCHIVE_MD5)
      file(REMOVE "${locationForArchive}")
      message(STATUS "MD5 mismatch. File deleted.")
    endif()
  endif()

  # Download the archive if it doesn't exist.
  if(NOT EXISTS "${locationForArchive}")
    message(STATUS "Downloading archive from ${url}...")
    file(DOWNLOAD "${url}" "${locationForArchive}")
    message(STATUS "Downloaded archive to ${locationForArchive}.")

    # Verify MD5 of the newly downloaded file.
    file(MD5 "${locationForArchive}" ARCHIVE_MD5)

    if(md5 STREQUAL ARCHIVE_MD5)
      message(STATUS "${locationForArchive} Verification successful.")
    else()
      message(FATAL_ERROR "${locationForArchive} Integrity check failed, please try to re-build project again.")
    endif()
  endif()
endfunction()

function(check_directory_exists_and_not_empty dir result_var)
  # Check if the directory exists
  if(EXISTS "${dir}")
    # Check if the directory is not empty
    file(GLOB dir_contents "${dir}/*")

    if(dir_contents)
      set(${result_var} TRUE PARENT_SCOPE)
    else()
      set(${result_var} FALSE PARENT_SCOPE)
      message(STATUS "Directory ${dir} exists but is empty!")
    endif()
  else()
    set(${result_var} FALSE PARENT_SCOPE)
    message(STATUS "Directory ${dir} does not exist!")
  endif()
endfunction()

# Direct Flutter build/run and npm release builds share Dacx's pinned resolver.
if(NOT "${FLUTTER_TARGET_PLATFORM}" STREQUAL "windows-x64")
  message(FATAL_ERROR "Dacx's local Windows libmpv provider supports windows-x64 only.")
endif()
get_filename_component(DACX_PROVIDER_REAL_DIR "${CMAKE_CURRENT_LIST_DIR}" REALPATH)
get_filename_component(DACX_ROOT "${DACX_PROVIDER_REAL_DIR}/../../../.." ABSOLUTE)
set(DACX_LIBMPV_RESOLVER "${DACX_ROOT}/scripts/get-libmpv.js")
set(DACX_LIBMPV_STAGER "${DACX_ROOT}/scripts/stage-windows-libmpv.js")
set(DACX_LIBMPV_PIN "${DACX_ROOT}/.libmpv")
find_program(DACX_NODE_EXECUTABLE NAMES node node.exe)
if(NOT DACX_NODE_EXECUTABLE)
  message(FATAL_ERROR "Node.js is required to resolve Dacx's pinned Windows libmpv. Run npm run get:libmpv:win after installing Node.js.")
endif()

set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
  "${DACX_LIBMPV_RESOLVER}"
  "${DACX_LIBMPV_STAGER}"
  "${DACX_LIBMPV_PIN}")
set(LIBMPV_SRC "${CMAKE_BINARY_DIR}/libmpv")
execute_process(
  COMMAND "${DACX_NODE_EXECUTABLE}" "${DACX_LIBMPV_STAGER}"
    --destination "${LIBMPV_SRC}"
  WORKING_DIRECTORY "${DACX_ROOT}"
  RESULT_VARIABLE DACX_LIBMPV_STAGE_RESULT
  OUTPUT_VARIABLE DACX_LIBMPV_STAGE_OUTPUT
  ERROR_VARIABLE DACX_LIBMPV_STAGE_ERROR
)
if(NOT DACX_LIBMPV_STAGE_RESULT EQUAL 0)
  message(FATAL_ERROR
    "Unable to stage verified win-x64 libmpv.\n"
    "Run npm run get:libmpv:win for download help.\n"
    "${DACX_LIBMPV_STAGE_OUTPUT}${DACX_LIBMPV_STAGE_ERROR}")
endif()
foreach(DACX_LIBMPV_REQUIRED
    "${LIBMPV_SRC}/libmpv-2.dll"
    "${LIBMPV_SRC}/libmpv.dll.a"
    "${LIBMPV_SRC}/include/client.h"
    "${LIBMPV_SRC}/include/render.h"
    "${LIBMPV_SRC}/include/render_gl.h"
    "${LIBMPV_SRC}/include/render_d3d11.h"
    "${LIBMPV_SRC}/include/stream_cb.h")
  if(NOT EXISTS "${DACX_LIBMPV_REQUIRED}")
    message(FATAL_ERROR "Verified Windows libmpv stage is incomplete: ${DACX_LIBMPV_REQUIRED}")
  endif()
endforeach()

# Revalidate and refresh the separate libmpv stage on every CMake build. This
# leaves the plugin's ANGLE tree and SDK untouched.
add_custom_target("${PROJECT_NAME}_LIBMPV_VERIFY" ALL
  COMMAND "${DACX_NODE_EXECUTABLE}" "${DACX_LIBMPV_STAGER}"
    --destination "${LIBMPV_SRC}"
  WORKING_DIRECTORY "${DACX_ROOT}"
  COMMENT "Verifying pinned Dacx win-x64 libmpv"
  VERBATIM)

# Find 7zip for ANGLE extraction; libmpv has already been safely extracted by
# the resolver and is never read from the legacy mpv-dev archive.
find_program(SEVENZ_EXECUTABLE NAMES 7z 7za 7zz)

# ------------------------------------------------------------------------------

# ANGLE archive containing the pre-built shared libraries & headers.
set(ANGLE "ANGLE.7z")

# Download URL & MD5 hash of the ANGLE archive.
set(ANGLE_URL "https://github.com/alexmercerind/flutter-windows-ANGLE-OpenGL-ES/releases/download/v1.0.1/ANGLE.7z")
set(ANGLE_MD5 "e866f13e8d552348058afaafe869b1ed")

# Download location of the ANGLE archive.
set(ANGLE_ARCHIVE "${CMAKE_BINARY_DIR}/${ANGLE}")
set(ANGLE_SRC "${CMAKE_BINARY_DIR}/ANGLE")
check_directory_exists_and_not_empty(${ANGLE_SRC} ANGLE_SRC_VALID)

# Resolve ANGLE only when its build tree is absent or empty. Flutter's plugin
# graph adds media_kit_video as a dependent target below the provider.
if(NOT ANGLE_SRC_VALID)
  download_and_verify(
    ${ANGLE_URL}
    ${ANGLE_MD5}
    ${ANGLE_ARCHIVE}
  )
  message(STATUS "Extracting ${ANGLE}...")
  make_directory("${ANGLE_SRC}")
  if(SEVENZ_EXECUTABLE)
    message(STATUS "Using 7zip for extraction: ${SEVENZ_EXECUTABLE}")
    set(ANGLE_EXTRACT_COMMAND
      COMMAND "${SEVENZ_EXECUTABLE}" x -y "${ANGLE_ARCHIVE}")
  else()
    message(STATUS "7zip not found, falling back to CMake tar")
    set(ANGLE_EXTRACT_COMMAND
      COMMAND "${CMAKE_COMMAND}" -E tar xzf "${ANGLE_ARCHIVE}")
  endif()
endif()

add_custom_target("${PROJECT_NAME}_ANGLE_EXTRACT" ALL)
if(NOT ANGLE_SRC_VALID)
  add_custom_command(
    TARGET "${PROJECT_NAME}_ANGLE_EXTRACT"
    POST_BUILD
    ${ANGLE_EXTRACT_COMMAND}
    WORKING_DIRECTORY "${ANGLE_SRC}"
    VERBATIM
  )
endif()

# ------------------------------------------------------------------------------
set(PLUGIN_NAME "media_kit_libs_windows_video_plugin")

add_library(
  ${PLUGIN_NAME} SHARED
  "include/media_kit_libs_windows_video/media_kit_libs_windows_video_plugin_c_api.h"
  "media_kit_libs_windows_video_plugin_c_api.cpp"
)
add_dependencies(${PLUGIN_NAME} "${PROJECT_NAME}_LIBMPV_VERIFY")

apply_standard_settings(${PLUGIN_NAME})

set_target_properties(
  ${PLUGIN_NAME}
  PROPERTIES
  CXX_VISIBILITY_PRESET
  hidden
)
target_compile_definitions(
  ${PLUGIN_NAME}
  PRIVATE
  FLUTTER_PLUGIN_IMPL
)

target_include_directories(
  ${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include"
)
target_link_libraries(
  ${PLUGIN_NAME}
  PRIVATE
  flutter
  flutter_wrapper_plugin
)

set(
  media_kit_libs_windows_video_bundled_libraries
  "${LIBMPV_SRC}/libmpv-2.dll"
  "${LIBMPV_SRC}/DISTRIBUTION.md"
  "${LIBMPV_SRC}/COPYING.LGPLv2.1"
  "${LIBMPV_SRC}/Copyright"
  "${LIBMPV_SRC}/THIRD-PARTY-NOTICES.txt"
  "${LIBMPV_SRC}/source-report.json"
  "${LIBMPV_SRC}/source-receipt.json"
  "${ANGLE_SRC}/d3dcompiler_47.dll"
  "${ANGLE_SRC}/libEGL.dll"
  "${ANGLE_SRC}/libGLESv2.dll"
  "${ANGLE_SRC}/vk_swiftshader.dll"
  "${ANGLE_SRC}/vulkan-1.dll"
  "${ANGLE_SRC}/zlib.dll"
  PARENT_SCOPE
)
