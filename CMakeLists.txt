cmake_minimum_required(VERSION 3.16)
project(ss C)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)

if(NOT CMAKE_CONFIGURATION_TYPES AND NOT CMAKE_BUILD_TYPE)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type" FORCE)
endif()

include(ProcessorCount)
ProcessorCount(SS_JOBS)
if(NOT SS_JOBS OR SS_JOBS LESS 1)
    set(SS_JOBS 4)
endif()

set(SS_ROOT         "${CMAKE_CURRENT_SOURCE_DIR}")
set(SS_LIBS_DIR     "${SS_ROOT}/libraries")
set(SS_LUAJIT_DIR   "${SS_LIBS_DIR}/LuaJIT-2.1")
set(SS_LIBYAML_DIR  "${SS_LIBS_DIR}/yaml-0.2.7")
set(SS_ARGPARSE_DIR "${SS_LIBS_DIR}/argparse-1.1.0")
set(SS_TERMBOX2_HDR "${SS_LIBS_DIR}/termbox2.h")

set(SS_STAGE_INC_DIR "${SS_LIBS_DIR}/include")
set(SS_STAGE_LIB_DIR "${SS_LIBS_DIR}/lib")

# --- 1. LuaJIT static library (built only when `make` runs) ---
set(SS_LJ_SRC "${SS_LUAJIT_DIR}/src")
set(_lj_staged_headers
    "${SS_STAGE_INC_DIR}/lua.h"
    "${SS_STAGE_INC_DIR}/lualib.h"
    "${SS_STAGE_INC_DIR}/lauxlib.h"
    "${SS_STAGE_INC_DIR}/luaconf.h"
    "${SS_STAGE_INC_DIR}/luajit.h"
)

if(WIN32)
    set(SS_LUAJIT_LIB "${SS_STAGE_LIB_DIR}/lua51.lib")
    set(_lj_built_lib "${SS_LJ_SRC}/lua51.lib")
    add_custom_command(
        OUTPUT "${SS_LUAJIT_LIB}" ${_lj_staged_headers}
        COMMAND ${CMAKE_COMMAND} -E make_directory "${SS_STAGE_INC_DIR}" "${SS_STAGE_LIB_DIR}"
        COMMAND cmd /c msvcbuild.bat static
        COMMAND ${CMAKE_COMMAND} -E copy_if_different "${_lj_built_lib}" "${SS_LUAJIT_LIB}"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different "${SS_LJ_SRC}/lua.h"     "${SS_STAGE_INC_DIR}/lua.h"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different "${SS_LJ_SRC}/lualib.h"  "${SS_STAGE_INC_DIR}/lualib.h"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different "${SS_LJ_SRC}/lauxlib.h" "${SS_STAGE_INC_DIR}/lauxlib.h"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different "${SS_LJ_SRC}/luaconf.h" "${SS_STAGE_INC_DIR}/luaconf.h"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different "${SS_LJ_SRC}/luajit.h"  "${SS_STAGE_INC_DIR}/luajit.h"
        WORKING_DIRECTORY "${SS_LJ_SRC}"
        COMMENT "Building static LuaJIT library"
        VERBATIM
    )
elseif(APPLE)
    set(SS_LUAJIT_LIB "${SS_STAGE_LIB_DIR}/libluajit.a")
    set(_lj_built_lib "${SS_LJ_SRC}/libluajit.a")
    if(CMAKE_OSX_DEPLOYMENT_TARGET)
        set(_lj_deploy_target "${CMAKE_OSX_DEPLOYMENT_TARGET}")
    elseif(DEFINED ENV{MACOSX_DEPLOYMENT_TARGET} AND NOT "$ENV{MACOSX_DEPLOYMENT_TARGET}" STREQUAL "")
        set(_lj_deploy_target "$ENV{MACOSX_DEPLOYMENT_TARGET}")
    else()
        execute_process(
            COMMAND sw_vers -productVersion
            OUTPUT_VARIABLE _sw_ver
            OUTPUT_STRIP_TRAILING_WHITESPACE
        )
        string(REGEX REPLACE "^([0-9]+\.[0-9]+).*" "\\1" _lj_deploy_target "${_sw_ver}")
        if(NOT _lj_deploy_target)
            set(_lj_deploy_target "14.0")
        endif()
    endif()
    add_custom_command(
        OUTPUT "${SS_LUAJIT_LIB}" ${_lj_staged_headers}
        COMMAND ${CMAKE_COMMAND} -E make_directory "${SS_STAGE_INC_DIR}" "${SS_STAGE_LIB_DIR}"
        COMMAND ${CMAKE_COMMAND} -E env MACOSX_DEPLOYMENT_TARGET=${_lj_deploy_target}
                make -C "${SS_LJ_SRC}" -j${SS_JOBS} BUILDMODE=static
        COMMAND ${CMAKE_COMMAND} -E copy_if_different "${_lj_built_lib}" "${SS_LUAJIT_LIB}"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different "${SS_LJ_SRC}/lua.h"     "${SS_STAGE_INC_DIR}/lua.h"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different "${SS_LJ_SRC}/lualib.h"  "${SS_STAGE_INC_DIR}/lualib.h"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different "${SS_LJ_SRC}/lauxlib.h" "${SS_STAGE_INC_DIR}/lauxlib.h"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different "${SS_LJ_SRC}/luaconf.h" "${SS_STAGE_INC_DIR}/luaconf.h"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different "${SS_LJ_SRC}/luajit.h"  "${SS_STAGE_INC_DIR}/luajit.h"
        COMMENT "Building static LuaJIT library"
        VERBATIM
    )
else()
    set(SS_LUAJIT_LIB "${SS_STAGE_LIB_DIR}/libluajit.a")
    set(_lj_built_lib "${SS_LJ_SRC}/libluajit.a")
    add_custom_command(
        OUTPUT "${SS_LUAJIT_LIB}" ${_lj_staged_headers}
        COMMAND ${CMAKE_COMMAND} -E make_directory "${SS_STAGE_INC_DIR}" "${SS_STAGE_LIB_DIR}"
        COMMAND make -C "${SS_LJ_SRC}" -j${SS_JOBS} BUILDMODE=static
        COMMAND ${CMAKE_COMMAND} -E copy_if_different "${_lj_built_lib}" "${SS_LUAJIT_LIB}"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different "${SS_LJ_SRC}/lua.h"     "${SS_STAGE_INC_DIR}/lua.h"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different "${SS_LJ_SRC}/lualib.h"  "${SS_STAGE_INC_DIR}/lualib.h"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different "${SS_LJ_SRC}/lauxlib.h" "${SS_STAGE_INC_DIR}/lauxlib.h"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different "${SS_LJ_SRC}/luaconf.h" "${SS_STAGE_INC_DIR}/luaconf.h"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different "${SS_LJ_SRC}/luajit.h"  "${SS_STAGE_INC_DIR}/luajit.h"
        COMMENT "Building static LuaJIT library"
        VERBATIM
    )
endif()

# --- 2. libyaml static library (built only when `make` runs) ---
set(SS_YAML_SRC_COPY "${SS_LIBS_DIR}/yaml-0.2.7-src")
set(SS_YAML_BUILD    "${SS_LIBS_DIR}/yaml-0.2.7-build")
if(WIN32)
    set(SS_YAML_LIB "${SS_STAGE_LIB_DIR}/yaml.lib")
    set(_yaml_built_glob "${SS_YAML_BUILD}/*yaml*.lib")
else()
    set(SS_YAML_LIB "${SS_STAGE_LIB_DIR}/libyaml.a")
    set(_yaml_built_glob "${SS_YAML_BUILD}/*yaml*.a")
endif()

set(_yaml_helper "${SS_LIBS_DIR}/build_yaml.cmake")
file(WRITE "${_yaml_helper}" [=[
file(REMOVE_RECURSE "${YAML_SRC_COPY}" "${YAML_BUILD}")
file(COPY "${YAML_SRC_DIR}/" DESTINATION "${YAML_SRC_COPY}")
file(MAKE_DIRECTORY "${YAML_SRC_COPY}/cmake" "${STAGE_LIB_DIR}")
if(NOT EXISTS "${YAML_SRC_COPY}/cmake/config.h.in")
    file(WRITE "${YAML_SRC_COPY}/cmake/config.h.in"
        "#define YAML_VERSION_MAJOR @YAML_VERSION_MAJOR@\n"
        "#define YAML_VERSION_MINOR @YAML_VERSION_MINOR@\n"
        "#define YAML_VERSION_PATCH @YAML_VERSION_PATCH@\n"
        "#define YAML_VERSION_STRING \"@YAML_VERSION_STRING@\"\n"
    )
endif()
if(NOT EXISTS "${YAML_SRC_COPY}/yamlConfig.cmake.in")
    file(WRITE "${YAML_SRC_COPY}/yamlConfig.cmake.in"
        "@PACKAGE_INIT@\n"
    )
endif()
execute_process(
    COMMAND "${CMAKE_COMMAND}"
        -S "${YAML_SRC_COPY}"
        -B "${YAML_BUILD}"
        "-DCMAKE_C_COMPILER=${C_COMPILER}"
        -DCMAKE_BUILD_TYPE=Release
        -DBUILD_SHARED_LIBS=OFF
        -DBUILD_TESTING=OFF
        -DCMAKE_POSITION_INDEPENDENT_CODE=ON
    RESULT_VARIABLE cfg_rc
)
if(NOT cfg_rc EQUAL 0)
    message(FATAL_ERROR "libyaml configure failed (${cfg_rc})")
endif()
execute_process(
    COMMAND "${CMAKE_COMMAND}" --build "${YAML_BUILD}" --config Release --parallel "${JOBS}"
    RESULT_VARIABLE bld_rc
)
if(NOT bld_rc EQUAL 0)
    message(FATAL_ERROR "libyaml build failed (${bld_rc})")
endif()
file(GLOB_RECURSE yaml_libs "${BUILT_GLOB}")
list(FILTER yaml_libs EXCLUDE REGEX "CMakeFiles|\\.dir|test")
if(NOT yaml_libs)
    message(FATAL_ERROR "Could not locate built static libyaml archive in ${YAML_BUILD}")
endif()
list(GET yaml_libs 0 chosen_yaml_lib)
file(COPY_FILE "${chosen_yaml_lib}" "${YAML_OUT_LIB}")
]=])

add_custom_command(
    OUTPUT "${SS_YAML_LIB}"
    COMMAND ${CMAKE_COMMAND}
        "-DYAML_SRC_DIR=${SS_LIBYAML_DIR}"
        "-DYAML_SRC_COPY=${SS_YAML_SRC_COPY}"
        "-DYAML_BUILD=${SS_YAML_BUILD}"
        "-DSTAGE_LIB_DIR=${SS_STAGE_LIB_DIR}"
        "-DYAML_OUT_LIB=${SS_YAML_LIB}"
        "-DBUILT_GLOB=${_yaml_built_glob}"
        "-DC_COMPILER=${CMAKE_C_COMPILER}"
        "-DJOBS=${SS_JOBS}"
        -P "${_yaml_helper}"
    COMMENT "Building static libyaml library"
    VERBATIM
)

# --- 3. argparse static library (built only when `make` runs) ---
set(SS_AP_BUILD "${SS_LIBS_DIR}/argparse-build")
if(WIN32)
    set(SS_AP_OBJ "${SS_AP_BUILD}/argparse.obj")
    set(SS_AP_LIB "${SS_STAGE_LIB_DIR}/argparse.lib")
    file(TO_NATIVE_PATH "${SS_AP_OBJ}" SS_AP_OBJ_NATIVE)
    file(TO_NATIVE_PATH "${SS_AP_LIB}" SS_AP_LIB_NATIVE)
    add_custom_command(
        OUTPUT "${SS_AP_LIB}"
        COMMAND ${CMAKE_COMMAND} -E make_directory "${SS_AP_BUILD}" "${SS_STAGE_LIB_DIR}"
        COMMAND ${CMAKE_C_COMPILER} /nologo /O2 /MD /I. /c argparse.c /Fo${SS_AP_OBJ_NATIVE}
        COMMAND lib /nologo /OUT:${SS_AP_LIB_NATIVE} ${SS_AP_OBJ_NATIVE}
        WORKING_DIRECTORY "${SS_ARGPARSE_DIR}"
        COMMENT "Building static argparse library"
        VERBATIM
    )
else()
    set(SS_AP_OBJ "${SS_AP_BUILD}/argparse.o")
    set(SS_AP_LIB "${SS_STAGE_LIB_DIR}/libargparse.a")
    add_custom_command(
        OUTPUT "${SS_AP_LIB}"
        COMMAND ${CMAKE_COMMAND} -E make_directory "${SS_AP_BUILD}" "${SS_STAGE_LIB_DIR}"
        COMMAND ${CMAKE_C_COMPILER} -O2 -fPIC -I. -c argparse.c -o "${SS_AP_OBJ}"
        COMMAND ar rcs "${SS_AP_LIB}" "${SS_AP_OBJ}"
        WORKING_DIRECTORY "${SS_ARGPARSE_DIR}"
        COMMENT "Building static argparse library"
        VERBATIM
    )
endif()

add_custom_target(ss_vendored_deps
    DEPENDS "${SS_LUAJIT_LIB}" ${_lj_staged_headers} "${SS_YAML_LIB}" "${SS_AP_LIB}"
)

# --- 4. Auto-generate ss_embed.h from ss.lua ---
set(SS_GENERATED_DIR "${CMAKE_CURRENT_BINARY_DIR}/generated")
file(MAKE_DIRECTORY "${SS_GENERATED_DIR}")
set(SS_EMBED_HEADER "${SS_GENERATED_DIR}/ss_embed.h")

add_custom_command(
    OUTPUT "${SS_EMBED_HEADER}"
    COMMAND ${CMAKE_COMMAND}
        -DSRC="${SS_ROOT}/ss.lua"
        -DDST="${SS_EMBED_HEADER}"
        -P "${SS_ROOT}/gen_embed.cmake"
    DEPENDS "${SS_ROOT}/ss.lua" "${SS_ROOT}/gen_embed.cmake"
    COMMENT "Embedding ss.lua into ss_embed.h"
)

# --- 5. Main executable ---
set(SS_SOURCES
    "${SS_ROOT}/src/main.c"
    "${SS_ROOT}/src/lua_argparse.c"
    "${SS_ROOT}/src/lua_yaml.c"
    "${SS_ROOT}/src/lua_ipc.c"
    "${SS_ROOT}/src/net.c"
    "${SS_ROOT}/src/tb2_impl.c"
    "${SS_EMBED_HEADER}"
)

add_executable(ss ${SS_SOURCES})
add_dependencies(ss ss_vendored_deps)

if(NOT MSVC)
    set_source_files_properties(
        "${SS_ROOT}/src/tb2_impl.c"
        PROPERTIES COMPILE_FLAGS "-Wno-unused-result"
    )
endif()

set_target_properties(ss PROPERTIES
    RUNTIME_OUTPUT_DIRECTORY "${SS_ROOT}"
    RUNTIME_OUTPUT_DIRECTORY_DEBUG "${SS_ROOT}"
    RUNTIME_OUTPUT_DIRECTORY_RELEASE "${SS_ROOT}"
)

target_include_directories(ss PRIVATE
    "${SS_GENERATED_DIR}"
    "${SS_STAGE_INC_DIR}"
    "${SS_YAML_BUILD}"
    "${SS_ROOT}/src"
    "${SS_ROOT}/include"
    "${SS_LIBS_DIR}"
    "${SS_ARGPARSE_DIR}"
    "${SS_LIBYAML_DIR}/include"
)

target_compile_definitions(ss PRIVATE YAML_DECLARE_STATIC)

target_link_libraries(ss PRIVATE
    "${SS_LUAJIT_LIB}"
    "${SS_YAML_LIB}"
    "${SS_AP_LIB}"
)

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