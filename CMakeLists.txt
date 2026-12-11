cmake_minimum_required(VERSION 3.20)
# Keep in sync with VERSION; the release version is informational.
project(npl VERSION 0.1.1 LANGUAGES C ASM)

set(CMAKE_C_STANDARD 99)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)

# The runtime and frozen stage0 use POSIX functions such as strdup. Under
# strict C99 on glibc they need an explicit feature-test macro; Darwin
# exposes them (and MAP_ANON) by default. This keeps the build portable
# without changing the C language level or the frozen bootstrap sources.
if(NOT APPLE AND NOT WIN32)
  add_compile_definitions(_DEFAULT_SOURCE)
endif()

# Keep explicit Debug/custom configurations; default builds run the compiler too.
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE RelWithDebInfo CACHE STRING "Build type" FORCE)
endif()

# Default generator and compiler (Apple clang on Darwin; auto-discovered on WIN32)
if(NOT CMAKE_C_COMPILER AND NOT WIN32)
  set(CMAKE_C_COMPILER /usr/bin/clang)
endif()

option(NPL_TARGET "target arch: arm64|amd64|rv64" "arm64")
option(NPL_BOOTSTRAP_STAGE "bootstrap stage to build" 0)

# Sanitizer builds. The conservative stack scan is annotated
# no_sanitize("address") in runtime/gc.c; everything else is instrumented.
# The two are mutually exclusive and neither is on by default.
option(NPL_ENABLE_ASAN "build with AddressSanitizer and UBSan" OFF)
option(NPL_ENABLE_TSAN "build with ThreadSanitizer" OFF)
option(NPL_MODEL_TRACE "emit JSONL runtime model traces for npl-trace-check" OFF)
option(NPL_ENABLE_TLS "build (npl tls) with Mbed TLS 3.6 LTS" ON)
if(NPL_MODEL_TRACE)
  add_compile_definitions(NPL_MODEL_TRACE=1)
endif()
if(NPL_ENABLE_ASAN AND NPL_ENABLE_TSAN)
  message(FATAL_ERROR "NPL_ENABLE_ASAN and NPL_ENABLE_TSAN are mutually exclusive")
endif()
if(NPL_ENABLE_ASAN)
  add_compile_options(-fsanitize=address,undefined -fno-omit-frame-pointer)
  add_link_options(-fsanitize=address,undefined)
endif()
if(NPL_ENABLE_TSAN)
  add_compile_options(-fsanitize=thread -fno-omit-frame-pointer)
  add_link_options(-fsanitize=thread)
endif()

# QBE binary (built in-tree)
set(QBE_SOURCE_DIR ${CMAKE_SOURCE_DIR}/external/qbe-1.3)
set(QBE_BIN ${CMAKE_BINARY_DIR}/qbe/qbe${CMAKE_EXECUTABLE_SUFFIX})

if(WIN32)
  # Build vendored QBE directly via CMake on Windows (no GNU make/uname needed).
  file(MAKE_DIRECTORY ${CMAKE_BINARY_DIR}/qbe)
  add_executable(qbe_native
    ${QBE_SOURCE_DIR}/main.c
    ${QBE_SOURCE_DIR}/util.c
    ${QBE_SOURCE_DIR}/parse.c
    ${QBE_SOURCE_DIR}/abi.c
    ${QBE_SOURCE_DIR}/cfg.c
    ${QBE_SOURCE_DIR}/mem.c
    ${QBE_SOURCE_DIR}/ssa.c
    ${QBE_SOURCE_DIR}/alias.c
    ${QBE_SOURCE_DIR}/load.c
    ${QBE_SOURCE_DIR}/copy.c
    ${QBE_SOURCE_DIR}/fold.c
    ${QBE_SOURCE_DIR}/gvn.c
    ${QBE_SOURCE_DIR}/gcm.c
    ${QBE_SOURCE_DIR}/simpl.c
    ${QBE_SOURCE_DIR}/ifopt.c
    ${QBE_SOURCE_DIR}/live.c
    ${QBE_SOURCE_DIR}/spill.c
    ${QBE_SOURCE_DIR}/rega.c
    ${QBE_SOURCE_DIR}/emit.c
    ${QBE_SOURCE_DIR}/amd64/targ.c
    ${QBE_SOURCE_DIR}/amd64/sysv.c
    ${QBE_SOURCE_DIR}/amd64/isel.c
    ${QBE_SOURCE_DIR}/amd64/emit.c
    ${QBE_SOURCE_DIR}/amd64/winabi.c
    ${QBE_SOURCE_DIR}/arm64/targ.c
    ${QBE_SOURCE_DIR}/arm64/abi.c
    ${QBE_SOURCE_DIR}/arm64/isel.c
    ${QBE_SOURCE_DIR}/arm64/emit.c
    ${QBE_SOURCE_DIR}/rv64/targ.c
    ${QBE_SOURCE_DIR}/rv64/abi.c
    ${QBE_SOURCE_DIR}/rv64/isel.c
    ${QBE_SOURCE_DIR}/rv64/emit.c
  )
  target_include_directories(qbe_native PRIVATE ${CMAKE_BINARY_DIR}/qbe ${QBE_SOURCE_DIR})
  target_compile_definitions(qbe_native PRIVATE Deftgt=T_amd64_win)
  target_compile_options(qbe_native PRIVATE -std=c99)
  set_target_properties(qbe_native PROPERTIES
    OUTPUT_NAME qbe
    RUNTIME_OUTPUT_DIRECTORY "$<1:${CMAKE_BINARY_DIR}/qbe>"
  )
  add_custom_target(qbe_build DEPENDS qbe_native)
else()
  # Build QBE as an external project (plain make, no dependency on cmake)
  add_custom_command(
    OUTPUT ${QBE_BIN}
    COMMAND ${CMAKE_COMMAND} -E make_directory ${CMAKE_BINARY_DIR}/qbe
    COMMAND make -C ${QBE_SOURCE_DIR} -j4
    COMMAND ${CMAKE_COMMAND} -E copy ${QBE_SOURCE_DIR}/qbe ${QBE_BIN}
    WORKING_DIRECTORY ${QBE_SOURCE_DIR}
    COMMENT "Building QBE"
    VERBATIM
  )
  add_custom_target(qbe_build DEPENDS ${QBE_BIN})
endif()

# In-process QBE 1.3 static library for nplc (P2.3).
set(NPL_QBE_SOURCES
  ${QBE_SOURCE_DIR}/util.c
  ${QBE_SOURCE_DIR}/parse.c
  ${QBE_SOURCE_DIR}/abi.c
  ${QBE_SOURCE_DIR}/cfg.c
  ${QBE_SOURCE_DIR}/mem.c
  ${QBE_SOURCE_DIR}/ssa.c
  ${QBE_SOURCE_DIR}/alias.c
  ${QBE_SOURCE_DIR}/load.c
  ${QBE_SOURCE_DIR}/copy.c
  ${QBE_SOURCE_DIR}/fold.c
  ${QBE_SOURCE_DIR}/gvn.c
  ${QBE_SOURCE_DIR}/gcm.c
  ${QBE_SOURCE_DIR}/ifopt.c
  ${QBE_SOURCE_DIR}/simpl.c
  ${QBE_SOURCE_DIR}/live.c
  ${QBE_SOURCE_DIR}/spill.c
  ${QBE_SOURCE_DIR}/rega.c
  ${QBE_SOURCE_DIR}/emit.c
  ${QBE_SOURCE_DIR}/amd64/targ.c
  ${QBE_SOURCE_DIR}/amd64/sysv.c
  ${QBE_SOURCE_DIR}/amd64/winabi.c
  ${QBE_SOURCE_DIR}/amd64/isel.c
  ${QBE_SOURCE_DIR}/amd64/emit.c
  ${QBE_SOURCE_DIR}/arm64/targ.c
  ${QBE_SOURCE_DIR}/arm64/abi.c
  ${QBE_SOURCE_DIR}/arm64/isel.c
  ${QBE_SOURCE_DIR}/arm64/emit.c
  ${QBE_SOURCE_DIR}/rv64/targ.c
  ${QBE_SOURCE_DIR}/rv64/abi.c
  ${QBE_SOURCE_DIR}/rv64/isel.c
  ${QBE_SOURCE_DIR}/rv64/emit.c
)
add_library(npl_qbe STATIC ${NPL_QBE_SOURCES})
target_include_directories(npl_qbe PRIVATE ${CMAKE_BINARY_DIR}/qbe ${QBE_SOURCE_DIR})
if(WIN32)
  target_compile_definitions(npl_qbe PRIVATE Deftgt=T_amd64_win)
elseif(APPLE)
  if(CMAKE_SYSTEM_PROCESSOR MATCHES "arm64|aarch64")
    target_compile_definitions(npl_qbe PRIVATE Deftgt=T_arm64_apple)
  else()
    target_compile_definitions(npl_qbe PRIVATE Deftgt=T_amd64_apple)
  endif()
elseif(CMAKE_SYSTEM_PROCESSOR MATCHES "arm64|aarch64")
  target_compile_definitions(npl_qbe PRIVATE Deftgt=T_arm64)
elseif(CMAKE_SYSTEM_PROCESSOR MATCHES "riscv64")
  target_compile_definitions(npl_qbe PRIVATE Deftgt=T_rv64)
else()
  target_compile_definitions(npl_qbe PRIVATE Deftgt=T_amd64_sysv)
endif()
target_compile_options(npl_qbe PRIVATE -std=c99)
set_target_properties(npl_qbe PROPERTIES
  ARCHIVE_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/qbe
)
set(NPL_QBE_ARCHIVE ${CMAKE_BINARY_DIR}/qbe/libnpl_qbe.a)
add_library(npl_qbe_embed OBJECT ${QBE_SOURCE_DIR}/qbe_embed.c)
target_include_directories(npl_qbe_embed PRIVATE ${CMAKE_BINARY_DIR}/qbe ${QBE_SOURCE_DIR})
if(WIN32)
  target_compile_definitions(npl_qbe_embed PRIVATE Deftgt=T_amd64_win)
elseif(APPLE)
  if(CMAKE_SYSTEM_PROCESSOR MATCHES "arm64|aarch64")
    target_compile_definitions(npl_qbe_embed PRIVATE Deftgt=T_arm64_apple)
  else()
    target_compile_definitions(npl_qbe_embed PRIVATE Deftgt=T_amd64_apple)
  endif()
elseif(CMAKE_SYSTEM_PROCESSOR MATCHES "arm64|aarch64")
  target_compile_definitions(npl_qbe_embed PRIVATE Deftgt=T_arm64)
elseif(CMAKE_SYSTEM_PROCESSOR MATCHES "riscv64")
  target_compile_definitions(npl_qbe_embed PRIVATE Deftgt=T_rv64)
else()
  target_compile_definitions(npl_qbe_embed PRIVATE Deftgt=T_amd64_sysv)
endif()
target_compile_options(npl_qbe_embed PRIVATE -std=c99)

# Discover the assembler/linker from clang to keep the pipeline native
set(AS_BIN /usr/bin/as)
set(LD_BIN /usr/bin/ld)

message(STATUS "NPL configuration:")
message(STATUS "  C compiler: ${CMAKE_C_COMPILER}")
message(STATUS "  Target:     ${NPL_TARGET}")
message(STATUS "  QBE:        ${QBE_BIN}")
message(STATUS "  TLS:        ${NPL_ENABLE_TLS}")

# Tests are driven by build/bin/npli tools/run-tests.scm, not CTest (docs/testing.md).
add_subdirectory(tools)
add_subdirectory(runtime)
add_subdirectory(lib)
include(cmake/NplToolchain.cmake)
