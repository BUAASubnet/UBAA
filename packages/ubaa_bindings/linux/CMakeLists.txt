# The Flutter tooling requires that developers have CMake 3.10 or later
# installed. You should not increase this version, as doing so will cause
# the plugin to fail to compile for some customers of the plugin.
cmake_minimum_required(VERSION 3.10)

# Project-level configuration.
set(PROJECT_NAME "ubaa_bindings")
project(${PROJECT_NAME} LANGUAGES CXX)

include("../cargokit/cmake/cargokit.cmake")
if(NOT DEFINED CARGOKIT_TARGET_TEMP_DIR AND NOT DEFINED ENV{CARGOKIT_TARGET_TEMP_DIR})
  if(DEFINED ENV{CARGO_TARGET_DIR})
    set(CARGOKIT_TARGET_TEMP_DIR "$ENV{CARGO_TARGET_DIR}")
  else()
    get_filename_component(UBAA_PLUGIN_DIR "${CMAKE_CURRENT_SOURCE_DIR}" REALPATH)
    get_filename_component(CARGOKIT_TARGET_TEMP_DIR "${UBAA_PLUGIN_DIR}/../../../target" ABSOLUTE)
  endif()
endif()
apply_cargokit(${PROJECT_NAME} ../../../crates/ubaa_flutter_bridge ubaa_flutter_bridge "")

# List of absolute paths to libraries that should be bundled with the plugin.
# This list could contain prebuilt libraries, or libraries created by an
# external build triggered from this build file.
set(ubaa_bindings_bundled_libraries
  "${${PROJECT_NAME}_cargokit_lib}"
  PARENT_SCOPE
)
