cmake_minimum_required(VERSION 3.16)
project(ss C)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)

if(NOT CMAKE_CONFIGURATION_TYPES AND NOT CMAKE_BUILD_TYPE)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type" FORCE)
endif()

if(WIN32)
    set(SS_OS "windows")
elseif(WIN32)
    target_link_libraries(ss PRIVATE ws2_32)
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
    "${CMAKE_CURRENT_SOURCE_DIR}/argparse/argparse.c"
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
    "${CMAKE_CURRENT_SOURCE_DIR}/argparse"
    "${SS_HEADERS_DIR}"
)

target_compile_definitions(ss PRIVATE YAML_DECLARE_STATIC)

file(GLOB SS_STATIC_LIBS "${SS_LIBS_DIR}/*.a" "${SS_LIBS_DIR}/*.lib")
if(NOT SS_STATIC_LIBS)
    message(FATAL_ERROR "No static libraries found in ${SS_LIBS_DIR}. Install luajit and libyaml first.")
endif()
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
