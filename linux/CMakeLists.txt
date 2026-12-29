# Project-level configuration.
cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# By default, "installing" just makes a relocatable bundle in the build
# directory. Set this before adding Flutter or plugin subprojects: they may
# start their own CMake projects and overwrite the initialized-to-default
# marker. Doing it here also persists the bundle prefix if a later configure
# step fails and Flutter retries against the same cache.
set(BUILD_BUNDLE_DIR "${PROJECT_BINARY_DIR}/bundle")
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "dacx")
# The unique GTK application identifier for this application. See:
# https://wiki.gnome.org/HowDoI/ChooseApplicationID
set(APPLICATION_ID "run.rosie.dacx")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(SET CMP0063 NEW)

# The runner loads from its sibling lib/ directory. Plugin shared objects are
# installed inside that directory and load their dependencies beside themselves.
set(CMAKE_INSTALL_RPATH "$ORIGIN/lib;$ORIGIN")

# Root filesystem for cross-building.
if(FLUTTER_TARGET_PLATFORM_SYSROOT)
  set(CMAKE_SYSROOT ${FLUTTER_TARGET_PLATFORM_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH ${CMAKE_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
  set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
endif()

# Define build configuration options.
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE "Debug" CACHE
    STRING "Flutter build mode" FORCE)
  set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
    "Debug" "Profile" "Release")
endif()

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_14)
  target_compile_options(${TARGET} PRIVATE -Wall -Werror)
  target_compile_options(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:-O3>")
  target_compile_definitions(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:NDEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# System-level dependencies.
find_package(PkgConfig REQUIRED)

# Resolve and stage the pinned libmpv source during CMake configure so direct
# `flutter build linux` and `flutter run -d linux` use the same verified
# headers/library as release builds. The generated mpv.pc takes precedence
# over distro pkg-config entries without changing GTK/GLib discovery.
find_program(DACX_NODE_EXECUTABLE node)
if(NOT DACX_NODE_EXECUTABLE)
  message(FATAL_ERROR "Node.js is required to resolve Dacx's pinned Linux libmpv.")
endif()
set(DACX_LIBMPV_STAGE_DIR "${CMAKE_BINARY_DIR}/dacx-libmpv")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
  "${CMAKE_CURRENT_SOURCE_DIR}/../.libmpv"
  "${CMAKE_CURRENT_SOURCE_DIR}/../resources/libmpv/checksums.json"
  "${CMAKE_CURRENT_SOURCE_DIR}/../scripts/stage-linux-libmpv.js"
  "${CMAKE_CURRENT_SOURCE_DIR}/../scripts/bundle-linux-native-libs.js")
execute_process(
  COMMAND "${DACX_NODE_EXECUTABLE}"
    "${CMAKE_CURRENT_SOURCE_DIR}/../scripts/stage-linux-libmpv.js"
    --destination "${DACX_LIBMPV_STAGE_DIR}"
  RESULT_VARIABLE DACX_LIBMPV_STAGE_RESULT
  OUTPUT_VARIABLE DACX_LIBMPV_STAGE_OUTPUT
  ERROR_VARIABLE DACX_LIBMPV_STAGE_ERROR
)
if(NOT DACX_LIBMPV_STAGE_RESULT EQUAL 0)
  message(FATAL_ERROR
    "Unable to stage verified linux-x64 libmpv.\n"
    "${DACX_LIBMPV_STAGE_OUTPUT}${DACX_LIBMPV_STAGE_ERROR}")
endif()
set(DACX_LIBMPV_PKG_CONFIG_DIR "${DACX_LIBMPV_STAGE_DIR}/lib/pkgconfig")
if(DEFINED ENV{PKG_CONFIG_PATH} AND NOT "$ENV{PKG_CONFIG_PATH}" STREQUAL "")
  set(ENV{PKG_CONFIG_PATH}
    "${DACX_LIBMPV_PKG_CONFIG_DIR}:$ENV{PKG_CONFIG_PATH}")
else()
  set(ENV{PKG_CONFIG_PATH} "${DACX_LIBMPV_PKG_CONFIG_DIR}")
endif()
execute_process(
  COMMAND "${PKG_CONFIG_EXECUTABLE}" --variable=includedir mpv
  RESULT_VARIABLE DACX_MPV_PKG_CONFIG_RESULT
  OUTPUT_VARIABLE DACX_MPV_INCLUDE_DIR
  OUTPUT_STRIP_TRAILING_WHITESPACE
)
execute_process(
  COMMAND "${PKG_CONFIG_EXECUTABLE}" --variable=libdir mpv
  RESULT_VARIABLE DACX_MPV_LIBDIR_RESULT
  OUTPUT_VARIABLE DACX_MPV_LIBRARY_DIR
  OUTPUT_STRIP_TRAILING_WHITESPACE
)
# The stage script writes mpv.pc with a canonical prefix and pkg-config escapes
# spaces, so compare canonical, unescaped paths (symlinked or spaced checkouts).
get_filename_component(DACX_LIBMPV_STAGE_REAL_DIR "${DACX_LIBMPV_STAGE_DIR}" REALPATH)
foreach(DACX_MPV_PKG_CONFIG_VARIABLE DACX_MPV_INCLUDE_DIR DACX_MPV_LIBRARY_DIR)
  string(REPLACE "\\ " " " ${DACX_MPV_PKG_CONFIG_VARIABLE} "${${DACX_MPV_PKG_CONFIG_VARIABLE}}")
  string(REPLACE "\\\\" "\\" ${DACX_MPV_PKG_CONFIG_VARIABLE} "${${DACX_MPV_PKG_CONFIG_VARIABLE}}")
endforeach()
if(NOT DACX_MPV_PKG_CONFIG_RESULT EQUAL 0 OR
   NOT DACX_MPV_LIBDIR_RESULT EQUAL 0 OR
   NOT DACX_MPV_INCLUDE_DIR STREQUAL "${DACX_LIBMPV_STAGE_REAL_DIR}/include" OR
   NOT DACX_MPV_LIBRARY_DIR STREQUAL "${DACX_LIBMPV_STAGE_REAL_DIR}/lib")
  message(FATAL_ERROR
    "pkg-config did not resolve Dacx's verified libmpv stage; refusing a host libmpv fallback.")
endif()
pkg_check_modules(GTK REQUIRED IMPORTED_TARGET gtk+-3.0)

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)

# Only the install-generated bundle's copy of the executable will launch
# correctly, since the resources must in the right relative locations. To avoid
# people trying to run the unbundled copy, put it in a subdirectory instead of
# the default top-level location.
set_target_properties(${BINARY_NAME}
  PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/intermediates_do_not_run"
)


# Dacx never uses JNI on desktop; disabling it keeps the jni plugin from building
# and bundling libdartjni.so when a JDK is installed on the build machine.
set(CMAKE_DISABLE_FIND_PACKAGE_JNI ON)

# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)

# Load libmpv from the bundle, as the release packages do. The build folder has
# a second copy, and two copies in one process stop the app when a video starts.
set_target_properties(media_kit_video_plugin PROPERTIES
  BUILD_WITH_INSTALL_RPATH TRUE
  INSTALL_RPATH "$ORIGIN"
)
target_link_options(${BINARY_NAME} PRIVATE
  "-Wl,-rpath-link,${DACX_LIBMPV_STAGE_DIR}/lib")


# === Installation ===
# Start with a clean build bundle directory every time.
install(CODE "
  file(REMOVE_RECURSE \"${BUILD_BUNDLE_DIR}/\")
  " COMPONENT Runtime)

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}/lib")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

# The runner and media_kit_video plugin were linked against this exact
# verified source. Keep its receipt, report, headers, and legal files beside
# the portable app so package staging can prove it did not change pins.
install(FILES "${DACX_LIBMPV_STAGE_DIR}/lib/libmpv.so.2"
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)
install(DIRECTORY "${DACX_LIBMPV_STAGE_DIR}/share/doc/dacx/libmpv/"
  DESTINATION "${CMAKE_INSTALL_PREFIX}/share/doc/dacx/libmpv"
  COMPONENT Runtime)

foreach(bundled_library ${PLUGIN_BUNDLED_LIBRARIES})
  install(FILES "${bundled_library}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endforeach(bundled_library)

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/linux/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   OPTIONAL
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
if(NOT CMAKE_BUILD_TYPE MATCHES "Debug")
  install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()
