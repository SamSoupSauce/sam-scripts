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
