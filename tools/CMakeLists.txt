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

  # Precompile CI runner and checker scripts into native binaries so CI jobs
  # do not pay npli interpretation overhead on every test harness invocation.
  file(GLOB_RECURSE ci_tool_sources CONFIGURE_DEPENDS
    ${CMAKE_SOURCE_DIR}/tools/*.scm ${CMAKE_SOURCE_DIR}/tools/*.sld
    ${CMAKE_SOURCE_DIR}/lib/*.scm ${CMAKE_SOURCE_DIR}/lib/*.sld)

  function(npl_add_ci_tool out_name source_rel)
    set(stage_dir ${CMAKE_CURRENT_BINARY_DIR}/ci-src/${out_name})
    set(out_bin ${CMAKE_CURRENT_BINARY_DIR}/${out_name})
    add_custom_command(
      OUTPUT ${out_bin}
      DEPENDS nplc ${CMAKE_BINARY_DIR}/bin/nplc npl_fs npl_time npl_unix npl_net
              npl_c_struct_layouts ${CMAKE_BINARY_DIR}/runtime/libnpl_runtime.a
              $<TARGET_FILE:npl_fs> $<TARGET_FILE:npl_time>
              $<TARGET_FILE:npl_unix> $<TARGET_FILE:npl_net>
              ${CMAKE_SOURCE_DIR}/${source_rel} ${ci_tool_sources}
      COMMAND ${CMAKE_COMMAND} -E make_directory ${stage_dir}
      COMMAND ${CMAKE_COMMAND} -E create_symlink ${CMAKE_SOURCE_DIR}/tools ${stage_dir}/tools
      COMMAND ${CMAKE_COMMAND} -E copy_if_different ${CMAKE_SOURCE_DIR}/${source_rel} ${stage_dir}/entry.scm
      COMMAND ${CMAKE_BINARY_DIR}/bin/nplc ${stage_dir}/entry.scm -o ${out_bin}
      COMMENT "CI tool: ${source_rel} -> ${out_name}"
      VERBATIM)
  endfunction()

  npl_add_ci_tool(ci-changes tools/ci-changes.scm)
  npl_add_ci_tool(run-tests tools/run-tests.scm)
  npl_add_ci_tool(check-test-shards tools/check-test-shards.scm)
  npl_add_ci_tool(check-separate-compilation tools/check-separate-compilation.scm)
  npl_add_ci_tool(check-driver-deps tools/check-driver-deps.scm)
  npl_add_ci_tool(check-optimizations tools/compiler-checks/optimizations.scm)
  npl_add_ci_tool(check-phase tools/check-phase.scm)
  npl_add_ci_tool(check-lsp tools/check-lsp.scm)

  add_custom_target(ci_tools DEPENDS
    ${CMAKE_CURRENT_BINARY_DIR}/ci-changes
    ${CMAKE_CURRENT_BINARY_DIR}/run-tests
    ${CMAKE_CURRENT_BINARY_DIR}/check-test-shards
    ${CMAKE_CURRENT_BINARY_DIR}/check-separate-compilation
    ${CMAKE_CURRENT_BINARY_DIR}/check-driver-deps
    ${CMAKE_CURRENT_BINARY_DIR}/check-optimizations
    ${CMAKE_CURRENT_BINARY_DIR}/check-phase
    ${CMAKE_CURRENT_BINARY_DIR}/check-lsp)
endif()
