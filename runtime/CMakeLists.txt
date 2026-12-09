# runtime/CMakeLists.txt — NPL runtime library

set(RUNTIME_SRC_DIR ${CMAKE_CURRENT_SOURCE_DIR})

add_library(npl_runtime_objects OBJECT
  ${RUNTIME_SRC_DIR}/alloc.c
  ${RUNTIME_SRC_DIR}/atomic.c
  ${RUNTIME_SRC_DIR}/clock.c
  ${RUNTIME_SRC_DIR}/complex.c
  ${RUNTIME_SRC_DIR}/control.c
  ${RUNTIME_SRC_DIR}/dynamic-context.c
  ${RUNTIME_SRC_DIR}/coordinator.c
  ${RUNTIME_SRC_DIR}/diag.c
  ${RUNTIME_SRC_DIR}/error.c
  ${RUNTIME_SRC_DIR}/ffi.c
  ${RUNTIME_SRC_DIR}/ffi-memory.c
  ${RUNTIME_SRC_DIR}/gc.c
  ${RUNTIME_SRC_DIR}/gc-sweep.c
  ${RUNTIME_SRC_DIR}/hashtable.c
  ${RUNTIME_SRC_DIR}/inexact.c
  ${RUNTIME_SRC_DIR}/io.c
  ${RUNTIME_SRC_DIR}/io-fd-table.c
  ${RUNTIME_SRC_DIR}/io-poller.c
  ${RUNTIME_SRC_DIR}/keyword.c
  ${RUNTIME_SRC_DIR}/lexer.c
  ${RUNTIME_SRC_DIR}/number_read.c
  ${RUNTIME_SRC_DIR}/numeric.c
  ${RUNTIME_SRC_DIR}/parameter.c
  ${RUNTIME_SRC_DIR}/parameter-localize.c
  ${RUNTIME_SRC_DIR}/platform.c
  ${RUNTIME_SRC_DIR}/port.c
  ${RUNTIME_SRC_DIR}/port-ready.c
  ${RUNTIME_SRC_DIR}/prompt.c
  ${RUNTIME_SRC_DIR}/read.c
  ${RUNTIME_SRC_DIR}/read-buffer.c
  ${RUNTIME_SRC_DIR}/read-directive.c
  ${RUNTIME_SRC_DIR}/read-neoteric.c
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
  ${RUNTIME_SRC_DIR}/value.c
  ${RUNTIME_SRC_DIR}/virtual-thread.c
  ${RUNTIME_SRC_DIR}/virtual-thread-helper.c
  ${RUNTIME_SRC_DIR}/virtual-thread-root.c
  ${RUNTIME_SRC_DIR}/virtual-thread-sched.c
  ${RUNTIME_SRC_DIR}/virtual-thread-timer.c
  ${RUNTIME_SRC_DIR}/write.c
)
if(WIN32)
  target_sources(npl_runtime_objects PRIVATE ${RUNTIME_SRC_DIR}/os-win32.c)
  # QBE amd64_win frames do not emit PE .pdata/.xdata unwind tables, so
  # longjmp across compiled frames must use non-SEH _setjmp(buf, NULL).
  target_compile_definitions(npl_runtime_objects PRIVATE __USE_MINGW_SETJMP_NON_SEH)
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
add_library(npl_runtime_shared_objects OBJECT
  ${RUNTIME_SRC_DIR}/alloc.c
  ${RUNTIME_SRC_DIR}/atomic.c
  ${RUNTIME_SRC_DIR}/clock.c
  ${RUNTIME_SRC_DIR}/complex.c
  ${RUNTIME_SRC_DIR}/control.c
  ${RUNTIME_SRC_DIR}/dynamic-context.c
  ${RUNTIME_SRC_DIR}/coordinator.c
  ${RUNTIME_SRC_DIR}/diag.c
  ${RUNTIME_SRC_DIR}/error.c
  ${RUNTIME_SRC_DIR}/ffi.c
  ${RUNTIME_SRC_DIR}/ffi-memory.c
  ${RUNTIME_SRC_DIR}/gc.c
  ${RUNTIME_SRC_DIR}/gc-sweep.c
  ${RUNTIME_SRC_DIR}/hashtable.c
  ${RUNTIME_SRC_DIR}/inexact.c
  ${RUNTIME_SRC_DIR}/io.c
  ${RUNTIME_SRC_DIR}/io-fd-table.c
  ${RUNTIME_SRC_DIR}/io-poller.c
  ${RUNTIME_SRC_DIR}/keyword.c
  ${RUNTIME_SRC_DIR}/lexer.c
  ${RUNTIME_SRC_DIR}/number_read.c
  ${RUNTIME_SRC_DIR}/numeric.c
  ${RUNTIME_SRC_DIR}/parameter.c
  ${RUNTIME_SRC_DIR}/parameter-localize.c
  ${RUNTIME_SRC_DIR}/platform.c
  ${RUNTIME_SRC_DIR}/port.c
  ${RUNTIME_SRC_DIR}/port-ready.c
  ${RUNTIME_SRC_DIR}/prompt.c
  ${RUNTIME_SRC_DIR}/read.c
  ${RUNTIME_SRC_DIR}/read-buffer.c
  ${RUNTIME_SRC_DIR}/read-directive.c
  ${RUNTIME_SRC_DIR}/read-neoteric.c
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
  ${RUNTIME_SRC_DIR}/value.c
  ${RUNTIME_SRC_DIR}/virtual-thread.c
  ${RUNTIME_SRC_DIR}/virtual-thread-helper.c
  ${RUNTIME_SRC_DIR}/virtual-thread-root.c
  ${RUNTIME_SRC_DIR}/virtual-thread-sched.c
  ${RUNTIME_SRC_DIR}/virtual-thread-timer.c
  ${RUNTIME_SRC_DIR}/write.c
)
if(WIN32)
  target_sources(npl_runtime_shared_objects PRIVATE ${RUNTIME_SRC_DIR}/os-win32.c)
  target_compile_definitions(npl_runtime_shared_objects PRIVATE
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

# C-only harnesses have no generated IL, so they must supply the two data
# slots the generated executable normally defines.  Do NOT link this into
# npl_runtime itself: generated programs define the same symbols.
add_executable(gc_stress
  ${RUNTIME_SRC_DIR}/gc_stress.c
  ${RUNTIME_SRC_DIR}/standalone-slots.c
)
target_include_directories(gc_stress PRIVATE ${RUNTIME_SRC_DIR})
target_link_libraries(gc_stress PRIVATE npl_runtime)
target_compile_options(gc_stress PRIVATE
  -std=c99 -Wall -Wextra -Wpedantic -Wno-unused-parameter -O2 -fno-omit-frame-pointer)
set_target_properties(gc_stress PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime)

add_executable(numeric_stress
  ${RUNTIME_SRC_DIR}/numeric_stress.c
  ${RUNTIME_SRC_DIR}/standalone-slots.c
)
target_include_directories(numeric_stress PRIVATE ${RUNTIME_SRC_DIR})
target_link_libraries(numeric_stress PRIVATE npl_runtime)
target_compile_options(numeric_stress PRIVATE
  -std=c99 -Wall -Wextra -Wpedantic -Wno-unused-parameter -O2 -fno-omit-frame-pointer)
set_target_properties(numeric_stress PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime)

# T1 acceptance: native TLS current context, per-thread stack limits and
# dynamic state, explicit attach/detach, and GC visibility of all roots.
add_executable(thread_test
  ${RUNTIME_SRC_DIR}/thread_test.c
  ${RUNTIME_SRC_DIR}/standalone-slots.c
)
target_include_directories(thread_test PRIVATE ${RUNTIME_SRC_DIR})
target_link_libraries(thread_test PRIVATE npl_runtime)
target_compile_options(thread_test PRIVATE
  -std=c99 -Wall -Wextra -Wpedantic -Wno-unused-parameter -O2 -fno-omit-frame-pointer)
set_target_properties(thread_test PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime)

# T4-D acceptance: concurrent parameterization cell creation, ordinary
# snapshot sharing, legacy clone/setter synchronization and forced GC.
add_executable(parameter_test
  ${RUNTIME_SRC_DIR}/parameter_test.c
  ${RUNTIME_SRC_DIR}/standalone-slots.c
)
target_include_directories(parameter_test PRIVATE ${RUNTIME_SRC_DIR})
target_link_libraries(parameter_test PRIVATE npl_runtime)
target_compile_options(parameter_test PRIVATE
  -std=c99 -Wall -Wextra -Wpedantic -Wno-unused-parameter -O2)
set_target_properties(parameter_test PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime)

# Localization topology and uncaptured extent reclamation.
add_executable(parameter_integrity_test
  ${RUNTIME_SRC_DIR}/parameter_integrity_test.c
  ${RUNTIME_SRC_DIR}/standalone-slots.c)
target_link_libraries(parameter_integrity_test PRIVATE npl_runtime)
target_compile_options(parameter_integrity_test PRIVATE
  -std=c99 -Wall -Wextra -Wpedantic -O2)
set_target_properties(parameter_integrity_test PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime)

# T2 acceptance: SRFI 18 heap objects, predicates, time, exceptions, and
# GC visibility of the rooted current-thread object.
add_executable(thread_object_test
  ${RUNTIME_SRC_DIR}/thread_object_test.c
  ${RUNTIME_SRC_DIR}/standalone-slots.c
)
target_include_directories(thread_object_test PRIVATE ${RUNTIME_SRC_DIR})
target_link_libraries(thread_object_test PRIVATE npl_runtime)
target_compile_options(thread_object_test PRIVATE
  -std=c99 -Wall -Wextra -Wpedantic -Wno-unused-parameter -O2 -fno-omit-frame-pointer)
set_target_properties(thread_object_test PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime)

# T2 acceptance: 1:1 pthread start/join, timeout, cooperative termination,
# mutex and condition-variable operations.
add_executable(thread_lifecycle_test
  ${RUNTIME_SRC_DIR}/thread_lifecycle_test.c
  ${RUNTIME_SRC_DIR}/standalone-slots.c
)
target_include_directories(thread_lifecycle_test PRIVATE ${RUNTIME_SRC_DIR})
target_link_libraries(thread_lifecycle_test PRIVATE npl_runtime)
target_compile_options(thread_lifecycle_test PRIVATE
  -std=c99 -Wall -Wextra -Wpedantic -Wno-unused-parameter -O2 -fno-omit-frame-pointer)
set_target_properties(thread_lifecycle_test PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime)

# T1.3 acceptance: a blocking libc call publishes its context for GC.
add_executable(blocking_io_test
  ${RUNTIME_SRC_DIR}/blocking_io_test.c
  ${RUNTIME_SRC_DIR}/standalone-slots.c
)
target_include_directories(blocking_io_test PRIVATE ${RUNTIME_SRC_DIR})
target_link_libraries(blocking_io_test PRIVATE npl_runtime)
target_compile_options(blocking_io_test PRIVATE
  -std=c99 -Wall -Wextra -Wpedantic -Wno-unused-parameter -O2 -fno-omit-frame-pointer)
set_target_properties(blocking_io_test PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime)

# T1.3 acceptance: shared-object lock under concurrent mutation + GC.
add_executable(shared_lock_test
  ${RUNTIME_SRC_DIR}/shared_lock_test.c
  ${RUNTIME_SRC_DIR}/standalone-slots.c
)
target_include_directories(shared_lock_test PRIVATE ${RUNTIME_SRC_DIR})
target_link_libraries(shared_lock_test PRIVATE npl_runtime)
target_compile_options(shared_lock_test PRIVATE
  -std=c99 -Wall -Wextra -Wpedantic -Wno-unused-parameter -O2 -fno-omit-frame-pointer)
set_target_properties(shared_lock_test PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime)

# T1.3 acceptance: multiple mutators, world-stop park/resume, scanning of
# parked threads' C stacks and register snapshots, cancellation, blocking.
add_executable(safepoint_test
  ${RUNTIME_SRC_DIR}/safepoint_test.c
  ${RUNTIME_SRC_DIR}/standalone-slots.c
)
target_include_directories(safepoint_test PRIVATE ${RUNTIME_SRC_DIR})
target_link_libraries(safepoint_test PRIVATE npl_runtime)
target_compile_options(safepoint_test PRIVATE
  -std=c99 -Wall -Wextra -Wpedantic -Wno-unused-parameter -O2 -fno-omit-frame-pointer)
set_target_properties(safepoint_test PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime)

# T2b acceptance: one-shot scheduler continuation, N virtual threads on one
# carrier, dynamic-state isolation and GC survival of suspended tokens.
add_executable(diag_test
  ${RUNTIME_SRC_DIR}/diag_test.c
  ${RUNTIME_SRC_DIR}/standalone-slots.c
)
target_include_directories(diag_test PRIVATE ${RUNTIME_SRC_DIR})
target_link_libraries(diag_test PRIVATE npl_runtime)
target_compile_options(diag_test PRIVATE
  -std=c99 -Wall -Wextra -Wpedantic -Wno-unused-parameter
  -fno-omit-frame-pointer
)
set_target_properties(diag_test PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime
)

add_executable(virtual_thread_test
  ${RUNTIME_SRC_DIR}/virtual_thread_test.c
  ${RUNTIME_SRC_DIR}/standalone-slots.c
)
target_include_directories(virtual_thread_test PRIVATE ${RUNTIME_SRC_DIR})
target_link_libraries(virtual_thread_test PRIVATE npl_runtime)
target_compile_options(virtual_thread_test PRIVATE
  -std=c99 -Wall -Wextra -Wpedantic -Wno-unused-parameter -O2 -fno-omit-frame-pointer)
set_target_properties(virtual_thread_test PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime)

# T3 acceptance: SRFI 230 object identity, CAS old-value results, pair
# snapshots, fixed-point counter histories, publication and GC barriers.
add_executable(atomic_test
  ${RUNTIME_SRC_DIR}/atomic_test.c
  ${RUNTIME_SRC_DIR}/standalone-slots.c
)
target_include_directories(atomic_test PRIVATE ${RUNTIME_SRC_DIR})
target_link_libraries(atomic_test PRIVATE npl_runtime)
target_compile_options(atomic_test PRIVATE
  -std=c99 -Wall -Wextra -Wpedantic -Wno-unused-parameter -O2)
set_target_properties(atomic_test PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime)

# T3-D measurement probe: locked reference vs weak-order scalar fast paths.
add_executable(atomic_bench
  ${RUNTIME_SRC_DIR}/atomic_bench.c
  ${RUNTIME_SRC_DIR}/standalone-slots.c
)
target_include_directories(atomic_bench PRIVATE ${RUNTIME_SRC_DIR})
target_link_libraries(atomic_bench PRIVATE npl_runtime)
target_compile_options(atomic_bench PRIVATE
  -std=c99 -Wall -Wextra -Wpedantic -Wno-unused-parameter -O2)
set_target_properties(atomic_bench PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime)

add_executable(io_poller_test
  ${RUNTIME_SRC_DIR}/io_poller_test.c
  ${RUNTIME_SRC_DIR}/standalone-slots.c
)
target_include_directories(io_poller_test PRIVATE ${RUNTIME_SRC_DIR})
target_link_libraries(io_poller_test PRIVATE npl_runtime)
target_compile_options(io_poller_test PRIVATE
  -std=c99 -Wall -Wextra -Wpedantic -Wno-unused-parameter -O2 -fno-omit-frame-pointer)
set_target_properties(io_poller_test PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime)

# P0 acceptance: late-loaded native package shares one registry, heap, and TLS
# context across executable, runtime, and dlopen'd plugin (shared & static).
if(NOT WIN32)
  add_library(late_dlopen_plugin SHARED
    ${RUNTIME_SRC_DIR}/late_dlopen_plugin.c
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
    ${RUNTIME_SRC_DIR}/late_dlopen_test.c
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
    ${RUNTIME_SRC_DIR}/late_dlopen_test.c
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
