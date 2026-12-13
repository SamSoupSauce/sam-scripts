cmake_minimum_required(VERSION 3.16)
project(ss C)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)

if(NOT CMAKE_CONFIGURATION_TYPES AND NOT CMAKE_BUILD_TYPE)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type" FORCE)
endif()

if(WIN32)
    set(SS_OS "windows")
elseif(ANDROID)
    set(SS_OS "android")
elseif(APPLE)
    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/pkg/artifacts/osx")
        set(SS_OS "osx")
    else()
        set(SS_OS "macos")
    endif()
else()
    set(SS_OS "linux")
endif()

set(SS_ARTIFACTS_DIR "${CMAKE_CURRENT_SOURCE_DIR}/pkg/artifacts/${SS_OS}")
set(SS_HEADERS_DIR   "${SS_ARTIFACTS_DIR}/headers")
set(SS_LIBS_DIR      "${SS_ARTIFACTS_DIR}/libraries")
set(SS_DL_CACHE_DIR  "${CMAKE_CURRENT_BINARY_DIR}/_deps_downloads")

# Pinned release versions & source archive URLs (override via cache/env if needed)
set(SS_LUAJIT_VERSION "v2.1.1741730670" CACHE STRING "Pinned LuaJIT release tag")
set(SS_LUAJIT_URL
    "https://github.com/LuaJIT/LuaJIT/archive/refs/tags/${SS_LUAJIT_VERSION}.tar.gz"
    CACHE STRING "Pinned LuaJIT source tar.gz URL"
)
set(SS_LIBYAML_VERSION "0.2.5" CACHE STRING "Pinned libyaml release version")
set(SS_LIBYAML_URL
    "https://github.com/yaml/libyaml/releases/download/${SS_LIBYAML_VERSION}/yaml-${SS_LIBYAML_VERSION}.tar.gz"
    CACHE STRING "Pinned libyaml source tar.gz URL"
)
set(SS_ARGPARSE_VERSION "1.1.0" CACHE STRING "Pinned argparse release version")
set(SS_ARGPARSE_URL
    "https://github.com/mpeterv/argparse/archive/refs/tags/${SS_ARGPARSE_VERSION}.tar.gz"
    CACHE STRING "Pinned argparse source tar.gz URL"
)

file(GLOB SS_STATIC_LIBS "${SS_LIBS_DIR}/*.a" "${SS_LIBS_DIR}/*.lib")
if(NOT SS_STATIC_LIBS)
    message(STATUS "Static dependencies not found in ${SS_LIBS_DIR}; downloading and building LuaJIT, libyaml, and argparse...")
    file(MAKE_DIRECTORY "${SS_DL_CACHE_DIR}")

    # Expose pinned URLs/versions to build_deps.sh and build_deps.lua
    set(ENV{SS_USE_CURL} "1")
    set(ENV{SS_DL_CACHE_DIR} "${SS_DL_CACHE_DIR}")
    set(ENV{SS_LUAJIT_VERSION} "${SS_LUAJIT_VERSION}")
    set(ENV{SS_LUAJIT_URL} "${SS_LUAJIT_URL}")
    set(ENV{SS_LIBYAML_VERSION} "${SS_LIBYAML_VERSION}")
    set(ENV{SS_LIBYAML_URL} "${SS_LIBYAML_URL}")
    set(ENV{SS_ARGPARSE_VERSION} "${SS_ARGPARSE_VERSION}")
    set(ENV{SS_ARGPARSE_URL} "${SS_ARGPARSE_URL}")

    if(WIN32)
        find_program(SS_LUA_BIN NAMES luajit lua PATHS "${CMAKE_CURRENT_SOURCE_DIR}")
        if(NOT SS_LUA_BIN)
            set(SS_LJ_BOOTSTRAP "${CMAKE_CURRENT_SOURCE_DIR}/pkg/src/windows/LuaJIT")
            set(SS_LJ_TARBALL "${SS_DL_CACHE_DIR}/luajit-${SS_LUAJIT_VERSION}.tar.gz")
            if(NOT EXISTS "${SS_LJ_BOOTSTRAP}/src/luajit.exe")
                file(REMOVE_RECURSE "${SS_LJ_BOOTSTRAP}")
                file(MAKE_DIRECTORY "${SS_LJ_BOOTSTRAP}")
                execute_process(
                    COMMAND curl -fsSL --retry 3 --retry-delay 2 "${SS_LUAJIT_URL}" -o "${SS_LJ_TARBALL}"
                    RESULT_VARIABLE _dl_rc
                )
                if(NOT _dl_rc EQUAL 0)
                    message(FATAL_ERROR "Failed to download LuaJIT archive with curl (exit ${_dl_rc}).")
                endif()
                execute_process(
                    COMMAND tar -xzf "${SS_LJ_TARBALL}" -C "${SS_LJ_BOOTSTRAP}" --strip-components=1
                    RESULT_VARIABLE _unt_rc
                )
                if(NOT _unt_rc EQUAL 0)
                    message(FATAL_ERROR "Failed to extract LuaJIT archive (exit ${_unt_rc}).")
                endif()
                execute_process(
                    COMMAND cmd /c msvcbuild.bat static
                    WORKING_DIRECTORY "${SS_LJ_BOOTSTRAP}/src"
                    RESULT_VARIABLE _lj_rc
                )
                if(NOT _lj_rc EQUAL 0)
                    message(FATAL_ERROR "Failed to bootstrap LuaJIT on Windows.")
                endif()
            endif()
            set(SS_LUA_BIN "${SS_LJ_BOOTSTRAP}/src/luajit.exe")
        endif()
        execute_process(
            COMMAND "${SS_LUA_BIN}" "${CMAKE_CURRENT_SOURCE_DIR}/scripts/build_deps.lua"
            WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
            RESULT_VARIABLE _deps_rc
        )
    else()
        execute_process(
            COMMAND bash "${CMAKE_CURRENT_SOURCE_DIR}/scripts/build_deps.sh"
            WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
            RESULT_VARIABLE _deps_rc
        )
    endif()
    if(NOT _deps_rc EQUAL 0)
        message(FATAL_ERROR "Dependency bootstrap script failed with exit code ${_deps_rc}.")
    endif()
    file(GLOB SS_STATIC_LIBS "${SS_LIBS_DIR}/*.a" "${SS_LIBS_DIR}/*.lib")
endif()

if(NOT SS_STATIC_LIBS)
    message(FATAL_ERROR "No static libraries found in ${SS_LIBS_DIR}. Install luajit, libyaml, and argparse first.")
endif()

# Auto-generate ss_embed.h from ss.lua inside the build directory
set(SS_GENERATED_DIR "${CMAKE_CURRENT_BINARY_DIR}/generated")
file(MAKE_DIRECTORY "${SS_GENERATED_DIR}")
set(SS_EMBED_HEADER "${SS_GENERATED_DIR}/ss_embed.h")

add_custom_command(
    OUTPUT "${SS_EMBED_HEADER}"
    COMMAND ${CMAKE_COMMAND}
        -DSRC="${CMAKE_CURRENT_SOURCE_DIR}/ss.lua"
        -DDST="${SS_EMBED_HEADER}"
        -P "${CMAKE_CURRENT_SOURCE_DIR}/gen_embed.cmake"
    DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/ss.lua" "${CMAKE_CURRENT_SOURCE_DIR}/gen_embed.cmake"
    COMMENT "Embedding ss.lua into ss_embed.h"
)

set(SS_SOURCES
    "${CMAKE_CURRENT_SOURCE_DIR}/src/main.c"
    "${CMAKE_CURRENT_SOURCE_DIR}/src/lua_argparse.c"
    "${CMAKE_CURRENT_SOURCE_DIR}/src/lua_yaml.c"
    "${CMAKE_CURRENT_SOURCE_DIR}/src/lua_ipc.c"
    "${CMAKE_CURRENT_SOURCE_DIR}/src/net.c"
    "${CMAKE_CURRENT_SOURCE_DIR}/src/tb2_impl.c"
    "${SS_EMBED_HEADER}"
)

add_executable(ss ${SS_SOURCES})

set_target_properties(ss PROPERTIES
    RUNTIME_OUTPUT_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
    RUNTIME_OUTPUT_DIRECTORY_DEBUG "${CMAKE_CURRENT_SOURCE_DIR}"
    RUNTIME_OUTPUT_DIRECTORY_RELEASE "${CMAKE_CURRENT_SOURCE_DIR}"
)

target_include_directories(ss PRIVATE
    "${SS_GENERATED_DIR}"
    "${CMAKE_CURRENT_SOURCE_DIR}/src"
    "${CMAKE_CURRENT_SOURCE_DIR}/include"
    "${SS_HEADERS_DIR}"
)

target_compile_definitions(ss PRIVATE YAML_DECLARE_STATIC)

target_link_libraries(ss PRIVATE ${SS_STATIC_LIBS})

if(WIN32)
    target_link_libraries(ss PRIVATE ws2_32)
elseif(ANDROID)
    target_link_libraries(ss PRIVATE m dl)
elseif(UNIX AND NOT APPLE)
    target_link_libraries(ss PRIVATE m dl pthread)
elseif(APPLE)
    target_link_libraries(ss PRIVATE m dl)
endif()

if(WIN32 AND MINGW)
    target_link_options(ss PRIVATE -Wl,--export-all-symbols)
elseif(UNIX AND NOT APPLE)
    target_link_options(ss PRIVATE -rdynamic)
endif()