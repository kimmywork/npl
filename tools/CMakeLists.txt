# QBE smoke test — verifies the full toolchain loop:
#   hand-written IL → qbe → asm → object → executable → runs and prints.

set(SMOKE_DIR ${CMAKE_BINARY_DIR}/smoke)

set(HELLO_SSA ${CMAKE_SOURCE_DIR}/tools/hello.ssa)
set(HELLO_S   ${SMOKE_DIR}/hello.s)
set(HELLO_O   ${SMOKE_DIR}/hello.o)
set(HELLO_BIN ${SMOKE_DIR}/hello${CMAKE_EXECUTABLE_SUFFIX})

if(WIN32)
  set(SMOKE_ASM_CMD ${CMAKE_C_COMPILER} -c -o ${HELLO_O} ${HELLO_S})
else()
  set(SMOKE_ASM_CMD ${AS_BIN} -o ${HELLO_O} ${HELLO_S})
endif()

add_custom_command(
  OUTPUT ${HELLO_BIN}
  DEPENDS ${HELLO_SSA} qbe_build
  COMMAND ${CMAKE_COMMAND} -E make_directory ${SMOKE_DIR}
  COMMAND ${QBE_BIN} -o ${HELLO_S} ${HELLO_SSA}
  COMMAND ${SMOKE_ASM_CMD}
  COMMAND ${CMAKE_C_COMPILER} -o ${HELLO_BIN} ${HELLO_O}
  COMMENT "Smoke: hello.ssa → exe"
  VERBATIM
)

add_custom_target(smoke DEPENDS ${HELLO_BIN})

# Running the binary is the assertion; there is no CTest test.
add_custom_target(smoke_run
  COMMAND ${HELLO_BIN}
  DEPENDS smoke
  VERBATIM
)

# nplc resolves project libraries relative to the program's directory.
# Stage the entry beside a tools/ link so that (tools libraries) resolves
# from the same checkout for native compilation and interpreted self-tests.
if(NOT WIN32)
  set(check_dir ${CMAKE_CURRENT_BINARY_DIR}/library-src)
  file(GLOB_RECURSE check_sources CONFIGURE_DEPENDS
    ${CMAKE_SOURCE_DIR}/tools/libraries/*.scm
    ${CMAKE_SOURCE_DIR}/lib/*.scm ${CMAKE_SOURCE_DIR}/lib/*.sld)
  add_custom_command(
    OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/library-checks
    DEPENDS nplc ${CMAKE_BINARY_DIR}/bin/nplc npl_time npl_unix npl_c_struct_layouts
            ${CMAKE_BINARY_DIR}/runtime/libnpl_runtime.a
            $<TARGET_FILE:npl_time> $<TARGET_FILE:npl_unix>
            ${CMAKE_SOURCE_DIR}/tools/libraries-tests.scm
            ${CMAKE_SOURCE_DIR}/tools/libraries.sld ${check_sources}
    COMMAND ${CMAKE_COMMAND} -E make_directory ${check_dir}
    COMMAND ${CMAKE_COMMAND} -E create_symlink ${CMAKE_SOURCE_DIR}/tools ${check_dir}/tools
    COMMAND ${CMAKE_COMMAND} -E copy_if_different ${CMAKE_SOURCE_DIR}/tools/libraries-tests.scm ${check_dir}/checks.scm
    COMMAND ${CMAKE_BINARY_DIR}/bin/nplc ${check_dir}/checks.scm -o ${CMAKE_CURRENT_BINARY_DIR}/library-checks
    VERBATIM)
  add_custom_target(library_checks DEPENDS ${CMAKE_CURRENT_BINARY_DIR}/library-checks)
endif()
