# runtime/CMakeLists.txt — NPL runtime library

set(RUNTIME_SRC_DIR ${CMAKE_CURRENT_SOURCE_DIR})

set(NPL_RUNTIME_SOURCES
  ${RUNTIME_SRC_DIR}/alloc.c
  ${RUNTIME_SRC_DIR}/atomic.c
  ${RUNTIME_SRC_DIR}/clock.c
  ${RUNTIME_SRC_DIR}/complex.c
  ${RUNTIME_SRC_DIR}/control.c
  ${RUNTIME_SRC_DIR}/dynamic-context.c
  ${RUNTIME_SRC_DIR}/coordinator.c
  ${RUNTIME_SRC_DIR}/dap.c
  ${RUNTIME_SRC_DIR}/dap-inspect.c
  ${RUNTIME_SRC_DIR}/dap-io.c
  ${RUNTIME_SRC_DIR}/dap-json.c
  ${RUNTIME_SRC_DIR}/debug.c
  ${RUNTIME_SRC_DIR}/diag.c
  ${RUNTIME_SRC_DIR}/error.c
  ${RUNTIME_SRC_DIR}/ffi.c
  ${RUNTIME_SRC_DIR}/fiber.c
  ${RUNTIME_SRC_DIR}/fiber_switch.S
  ${RUNTIME_SRC_DIR}/ffi-memory.c
  ${RUNTIME_SRC_DIR}/gc.c
  ${RUNTIME_SRC_DIR}/gc-sweep.c
  ${RUNTIME_SRC_DIR}/gc-parallel-mark.c
  ${RUNTIME_SRC_DIR}/bibop.c
  ${RUNTIME_SRC_DIR}/bibop-boxed.c
  ${RUNTIME_SRC_DIR}/gc-handles.c
  ${RUNTIME_SRC_DIR}/hashtable.c
  ${RUNTIME_SRC_DIR}/inexact.c
  ${RUNTIME_SRC_DIR}/io.c
  ${RUNTIME_SRC_DIR}/io-fd-table.c
  ${RUNTIME_SRC_DIR}/io-poller.c
  ${RUNTIME_SRC_DIR}/keyword.c
  ${RUNTIME_SRC_DIR}/lexer.c
  ${RUNTIME_SRC_DIR}/model-trace.c
  ${RUNTIME_SRC_DIR}/number_read.c
  ${RUNTIME_SRC_DIR}/numeric.c
  ${RUNTIME_SRC_DIR}/orgasm_vm.c
  ${RUNTIME_SRC_DIR}/parameter.c
  ${RUNTIME_SRC_DIR}/parameter-localize.c
  ${RUNTIME_SRC_DIR}/platform.c
  ${RUNTIME_SRC_DIR}/port-predicates.c
  ${RUNTIME_SRC_DIR}/port.c
  ${RUNTIME_SRC_DIR}/port_custom.c
  ${RUNTIME_SRC_DIR}/profile-counts.c
  ${RUNTIME_SRC_DIR}/port-ready.c
  ${RUNTIME_SRC_DIR}/prompt.c
  ${RUNTIME_SRC_DIR}/qbe-stub.c
  ${RUNTIME_SRC_DIR}/segment.c
  ${RUNTIME_SRC_DIR}/shared-lock.c
  ${RUNTIME_SRC_DIR}/stack.c
  ${RUNTIME_SRC_DIR}/string.c
  ${RUNTIME_SRC_DIR}/symbol.c
  ${RUNTIME_SRC_DIR}/test-deadline.c
  ${RUNTIME_SRC_DIR}/thread.c
  ${RUNTIME_SRC_DIR}/thread-sched.c
  ${RUNTIME_SRC_DIR}/thread-entry.c
  ${RUNTIME_SRC_DIR}/thread-lifecycle.c
  ${RUNTIME_SRC_DIR}/thread-start-root.c
  ${RUNTIME_SRC_DIR}/trampoline.c
  ${RUNTIME_SRC_DIR}/unicode.c
  ${RUNTIME_SRC_DIR}/bytevector.c
  ${RUNTIME_SRC_DIR}/value.c
  ${RUNTIME_SRC_DIR}/virtual-thread.c
  ${RUNTIME_SRC_DIR}/virtual-thread-helper.c
  ${RUNTIME_SRC_DIR}/virtual-thread-root.c
  ${RUNTIME_SRC_DIR}/virtual-thread-sched.c
  ${RUNTIME_SRC_DIR}/write.c
)

if(NOT WIN32)
  list(APPEND NPL_RUNTIME_SOURCES ${RUNTIME_SRC_DIR}/process-wait.c)
endif()
add_library(npl_runtime_objects OBJECT ${NPL_RUNTIME_SOURCES})
if(WIN32)
  target_sources(npl_runtime_objects PRIVATE ${RUNTIME_SRC_DIR}/os-win32.c)
  # QBE amd64_win frames do not emit PE .pdata/.xdata unwind tables, so
  # longjmp across compiled frames must use non-SEH _setjmp(buf, NULL).
  target_compile_definitions(npl_runtime_objects PRIVATE
    NPL_RUNTIME_INTERNAL
    __USE_MINGW_SETJMP_NON_SEH
  )
endif()

target_include_directories(npl_runtime_objects PUBLIC ${RUNTIME_SRC_DIR})
# Keep frame pointers in the runtime: glibc setjmp() PTR_MANGLEs %rbp / x29,
# so a caller's live NplVal kept in that register would vanish from jmp_buf
# scans. With -fno-omit-frame-pointer, safepoint/GC entries push the caller's
# unmangled frame pointer onto the scanned C stack and never repurpose it.
target_compile_options(npl_runtime_objects PRIVATE
  -std=c99 -Wall -Wextra -Wpedantic
  -Wno-unused-parameter
  -fno-omit-frame-pointer
)
if(NOT APPLE AND NOT WIN32)
  target_compile_options(npl_runtime_objects PRIVATE
    -ffunction-sections -fdata-sections
  )
endif()
set_target_properties(npl_runtime_objects PROPERTIES POSITION_INDEPENDENT_CODE ON)

add_library(npl_runtime STATIC $<TARGET_OBJECTS:npl_runtime_objects>)
target_include_directories(npl_runtime PUBLIC ${RUNTIME_SRC_DIR})
# libm (inexact math); a separate library on Linux, part of libSystem on macOS.
if(WIN32)
  target_link_libraries(npl_runtime PUBLIC m -Wl,-Bstatic pthread -Wl,-Bdynamic psapi ws2_32)
else()
  target_link_libraries(npl_runtime PUBLIC m)
endif()
set_target_properties(npl_runtime PROPERTIES
  ARCHIVE_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime
)

# Dynamic runtime for npli and nplc --native=shared.  It is one shared
# runtime instance: native package shared objects depend on it instead of
# each carrying a copy of the runtime.
add_library(npl_runtime_shared_objects OBJECT ${NPL_RUNTIME_SOURCES})
if(WIN32)
  target_sources(npl_runtime_shared_objects PRIVATE ${RUNTIME_SRC_DIR}/os-win32.c)
  target_compile_definitions(npl_runtime_shared_objects PRIVATE
    NPL_RUNTIME_INTERNAL
    NPL_RUNTIME_SHARED_DLL
    __USE_MINGW_SETJMP_NON_SEH
  )
endif()
target_include_directories(npl_runtime_shared_objects PUBLIC ${RUNTIME_SRC_DIR})
target_compile_options(npl_runtime_shared_objects PRIVATE
  -std=c99 -Wall -Wextra -Wpedantic
  -Wno-unused-parameter
  -fno-omit-frame-pointer
)
# The old NPL_RUNTIME_SHARED C macro selected who defined npl_stack_limit /
# npl_opaque_zero.  The executable now owns both slots in every link mode
# (program.scm); on Windows, npl_runtime_slots.o binds those executable-owned
# slots into libnpl_runtime.dll before main() runs.
set_target_properties(npl_runtime_shared_objects PROPERTIES POSITION_INDEPENDENT_CODE ON)

add_library(npl_runtime_shared SHARED $<TARGET_OBJECTS:npl_runtime_shared_objects>)
target_include_directories(npl_runtime_shared PUBLIC ${RUNTIME_SRC_DIR})
# Do not ask the linker to reject undefined symbols here. The shared runtime
# deliberately leaves npl_stack_limit, npl_gc_stop_requested and
# npl_opaque_zero undefined: generated programs and the C harnesses define
# them, and the library resolves them from the executable. --no-undefined
# breaks the Linux toolchain build, and the Apple equivalent is deprecated
# and ignored. Keeping the two source lists in step is a review concern; a
# file in one list only fails at load time in script mode, which the unit
# suite catches.
if(WIN32)
  target_link_libraries(npl_runtime_shared PUBLIC m -Wl,-Bstatic pthread -Wl,-Bdynamic psapi ws2_32)
  target_link_options(npl_runtime_shared PRIVATE -Wl,--export-all-symbols)
  set_target_properties(npl_runtime_shared PROPERTIES
    PREFIX "lib"
    OUTPUT_NAME npl_runtime
    RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime
    ARCHIVE_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime
    LIBRARY_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime
  )
  # Executable-side constructor object that binds PE-owned npl_stack_limit and
  # npl_gc_stop_requested into libnpl_runtime.dll.
  set(NPL_WIN_SLOTS_OBJ ${CMAKE_BINARY_DIR}/runtime/npl_runtime_slots.o)
  add_custom_command(
    OUTPUT ${NPL_WIN_SLOTS_OBJ}
    DEPENDS ${RUNTIME_SRC_DIR}/win32-exe-slots.c ${RUNTIME_SRC_DIR}/npl.h
    COMMAND ${CMAKE_COMMAND} -E make_directory ${CMAKE_BINARY_DIR}/runtime
    COMMAND ${CMAKE_C_COMPILER} -std=c99 -O2 -Wall -Wextra -Wpedantic
            -I${RUNTIME_SRC_DIR} -c ${RUNTIME_SRC_DIR}/win32-exe-slots.c
            -o ${NPL_WIN_SLOTS_OBJ}
    COMMENT "runtime: npl_runtime_slots.o (Windows DLL slot bridge)"
    VERBATIM)
  add_custom_target(npl_runtime_win_slots DEPENDS ${NPL_WIN_SLOTS_OBJ})
  install(TARGETS npl_runtime_shared
    RUNTIME DESTINATION bin
    ARCHIVE DESTINATION lib/npl
    LIBRARY DESTINATION lib/npl)
  install(FILES ${NPL_WIN_SLOTS_OBJ} DESTINATION lib/npl)
else()
  target_link_libraries(npl_runtime_shared PUBLIC m)
  if(APPLE)
    # The generated executable owns the npl_stack_limit TLS slot and the
    # npl_opaque_zero data slot (program.scm emits them).  The shared runtime
    # declares both extern and resolves them through the loader; every native
    # package reaches the same slots, never independent copies.
    target_link_options(npl_runtime_shared PRIVATE -undefined dynamic_lookup)
  endif()
  set_target_properties(npl_runtime_shared PROPERTIES
    OUTPUT_NAME npl_runtime
    LIBRARY_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime
    INSTALL_NAME_DIR "@rpath"
  )
  if(APPLE)
    set_target_properties(npl_runtime_shared PROPERTIES
      INSTALL_RPATH "@loader_path")
  else()
    set_target_properties(npl_runtime_shared PROPERTIES
      INSTALL_RPATH "$ORIGIN")
  endif()
  install(TARGETS npl_runtime_shared LIBRARY DESTINATION lib/npl)
endif()

# C-only harnesses live under tests/runtime/ and have no generated IL, so they
# supply standalone-slots.c.  Do NOT link standalone-slots.c into npl_runtime
# itself: generated programs define the same symbols.
set(RUNTIME_TEST_DIR ${CMAKE_SOURCE_DIR}/tests/runtime)

function(npl_add_runtime_test target_name source_file)
  add_executable(${target_name}
    ${RUNTIME_TEST_DIR}/${source_file}
    ${RUNTIME_SRC_DIR}/standalone-slots.c
  )
  target_include_directories(${target_name} PRIVATE ${RUNTIME_SRC_DIR})
  target_link_libraries(${target_name} PRIVATE npl_runtime)
  target_compile_options(${target_name} PRIVATE
    -std=c99 -Wall -Wextra -Wpedantic -Wno-unused-parameter -O2 -fno-omit-frame-pointer)
  set_target_properties(${target_name} PROPERTIES
    RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime)
endfunction()

npl_add_runtime_test(gc_stress               gc_stress.c)
npl_add_runtime_test(gc_old_compaction_test  gc_old_compaction_test.c)
npl_add_runtime_test(gc_parallel_mark_test   gc_parallel_mark_test.c)
npl_add_runtime_test(gc_bibop_boxed_test     gc_bibop_boxed_test.c)
npl_add_runtime_test(numeric_stress          numeric_stress.c)
npl_add_runtime_test(thread_test             thread_test.c)
npl_add_runtime_test(parameter_test          parameter_test.c)
npl_add_runtime_test(parameter_integrity_test parameter_integrity_test.c)
npl_add_runtime_test(thread_object_test      thread_object_test.c)
npl_add_runtime_test(thread_lifecycle_test   thread_lifecycle_test.c)
npl_add_runtime_test(blocking_io_test        blocking_io_test.c)
npl_add_runtime_test(shared_lock_test        shared_lock_test.c)
npl_add_runtime_test(safepoint_test          safepoint_test.c)
npl_add_runtime_test(diag_test               diag_test.c)
npl_add_runtime_test(virtual_thread_test     virtual_thread_test.c)
npl_add_runtime_test(atomic_test             atomic_test.c)
npl_add_runtime_test(atomic_bench            atomic_bench.c)
npl_add_runtime_test(io_poller_test          io_poller_test.c)
npl_add_runtime_test(hardening_test          hardening_test.c)
npl_add_runtime_test(pbt_runtime_test        pbt_runtime_test.c)
npl_add_runtime_test(handle_pin_test         handle_pin_test.c)
npl_add_runtime_test(status_primitives_test  status_primitives_test.c)

# P0 acceptance: late-loaded native package shares one registry, heap, and TLS
# context across executable, runtime, and dlopen'd plugin (shared & static).
if(NOT WIN32)
  add_library(late_dlopen_plugin SHARED
    ${RUNTIME_TEST_DIR}/late_dlopen_plugin.c
  )
  target_include_directories(late_dlopen_plugin PRIVATE ${RUNTIME_SRC_DIR})
  target_compile_options(late_dlopen_plugin PRIVATE
    -std=c99 -Wall -Wextra -Wpedantic -Wno-unused-parameter -O2)
  if(APPLE)
    target_link_options(late_dlopen_plugin PRIVATE -undefined dynamic_lookup)
  endif()
  set_target_properties(late_dlopen_plugin PROPERTIES
    LIBRARY_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime)

  add_executable(late_dlopen_test_shared
    ${RUNTIME_TEST_DIR}/late_dlopen_test.c
    ${RUNTIME_SRC_DIR}/standalone-slots.c
  )
  target_include_directories(late_dlopen_test_shared PRIVATE ${RUNTIME_SRC_DIR})
  target_link_libraries(late_dlopen_test_shared PRIVATE npl_runtime_shared dl)
  target_compile_options(late_dlopen_test_shared PRIVATE
    -std=c99 -Wall -Wextra -Wpedantic -Wno-unused-parameter -O2)
  set_target_properties(late_dlopen_test_shared PROPERTIES
    RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime
    BUILD_RPATH "${CMAKE_BINARY_DIR}/runtime")

  add_executable(late_dlopen_test_static
    ${RUNTIME_TEST_DIR}/late_dlopen_test.c
    ${RUNTIME_SRC_DIR}/standalone-slots.c
  )
  target_include_directories(late_dlopen_test_static PRIVATE ${RUNTIME_SRC_DIR})
  target_link_libraries(late_dlopen_test_static PRIVATE npl_runtime dl)
  target_link_options(late_dlopen_test_static PRIVATE -rdynamic)
  target_compile_options(late_dlopen_test_static PRIVATE
    -std=c99 -Wall -Wextra -Wpedantic -Wno-unused-parameter -O2)
  set_target_properties(late_dlopen_test_static PROPERTIES
    RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime)
endif()
