# Build nplc from the canonical SSA seed and npli with that nplc, and define
# the install layout that nplc and npli resolve relative to themselves:
#
#   <prefix>/bin/nplc, <prefix>/bin/npli
#   <prefix>/libexec/npl/qbe
#   <prefix>/lib/npl/libnpl_runtime.a
#   <prefix>/share/npl/lib/...        standard, compiler, REPL, and (npl ...) libraries
#   <prefix>/include/npl/npl.h        runtime ABI for C functions (docs/ffi.md)
#
# nplc and npli have no build-time paths compiled in except npli's REPL-STDLIB
# fallback, which install overrides by locating share/npl/lib first.

set(NPL_BIN_DIR ${CMAKE_BINARY_DIR}/bin)
set(NPLC_BIN ${NPL_BIN_DIR}/nplc${CMAKE_EXECUTABLE_SUFFIX})
set(NPLI_BIN ${NPL_BIN_DIR}/npli${CMAKE_EXECUTABLE_SUFFIX})
set(NPL_SEED ${CMAKE_BINARY_DIR}/bootstrap/current.nplb)
add_custom_target(npl_bootstrap_seed
  COMMAND ${CMAKE_COMMAND} -DOUTPUT=${NPL_SEED} -P ${CMAKE_SOURCE_DIR}/cmake/BootstrapSeed.cmake
  BYPRODUCTS ${NPL_SEED}
  VERBATIM)
set(NPL_RUNTIME_ARCHIVE ${CMAKE_BINARY_DIR}/runtime/libnpl_runtime.a)

if(WIN32)
  set(NPLC_LINK_LIBS -lm -Wl,-Bstatic -lpthread -Wl,-Bdynamic -lpsapi -lws2_32)
else()
  set(NPLC_LINK_LIBS -lm)
endif()

find_program(NPL_PYTHON NAMES python3 python REQUIRED)

add_custom_command(
  OUTPUT ${NPLC_BIN}
  DEPENDS ${NPL_SEED} npl_bootstrap_seed qbe_build npl_qbe npl_qbe_embed npl_runtime
          ${CMAKE_SOURCE_DIR}/tools/build_nplc_from_seed.py
  COMMAND ${CMAKE_COMMAND} -E make_directory ${NPL_BIN_DIR}
  COMMAND ${NPL_PYTHON} ${CMAKE_SOURCE_DIR}/tools/build_nplc_from_seed.py
          ${QBE_BIN} ${CMAKE_C_COMPILER} ${NPL_SEED} ${NPLC_BIN}
          $<TARGET_OBJECTS:npl_qbe_embed> ${NPL_QBE_ARCHIVE}
          ${NPL_RUNTIME_ARCHIVE} ${NPLC_LINK_LIBS} ${NPL_EXTRA_LINK_FLAGS}
  COMMENT "nplc: canonical seed -> executable"
  VERBATIM)
add_custom_target(nplc ALL DEPENDS ${NPLC_BIN})

set(NPLI_WRAPPER ${CMAKE_BINARY_DIR}/repl-main.scm)
# Escape the two paths embedded in Scheme string literals.
string(REPLACE "\\" "\\\\" NPL_SOURCE_LITERAL "${CMAKE_SOURCE_DIR}")
string(REPLACE "\"" "\\\"" NPL_SOURCE_LITERAL "${NPL_SOURCE_LITERAL}")
configure_file(${CMAKE_SOURCE_DIR}/cmake/repl-main.scm.in ${NPLI_WRAPPER} @ONLY)
file(GLOB_RECURSE NPLI_SOURCES CONFIGURE_DEPENDS
  ${CMAKE_SOURCE_DIR}/src/repl/*.scm
  ${CMAKE_SOURCE_DIR}/src/compiler/*.scm
  ${CMAKE_SOURCE_DIR}/lib/*.sld
  ${CMAKE_SOURCE_DIR}/lib/*.scm)

if(WIN32)
  # Mirror the install layout by copy on Windows (symlinks need elevation or
  # Developer Mode).  Runtime and core package DLLs are also placed in bin/
  # because Windows searches the executable directory for DLL dependencies.
  set(NPL_RUNTIME_SHARED ${CMAKE_BINARY_DIR}/lib/npl/libnpl_runtime.dll)
  set(NPL_RUNTIME_IMPLIB ${CMAKE_BINARY_DIR}/lib/npl/libnpl_runtime.dll.a)
  set(NPL_RUNTIME_SLOTS ${CMAKE_BINARY_DIR}/lib/npl/npl_runtime_slots.o)
  set(NPL_TREE_LINKS
    ${CMAKE_BINARY_DIR}/libexec/npl/qbe${CMAKE_EXECUTABLE_SUFFIX}
    ${CMAKE_BINARY_DIR}/lib/npl/libnpl_runtime.a
    ${NPL_RUNTIME_SHARED}
    ${NPL_RUNTIME_IMPLIB}
    ${NPL_RUNTIME_SLOTS}
    ${CMAKE_BINARY_DIR}/bin/libnpl_runtime.dll
    ${CMAKE_BINARY_DIR}/include/npl/npl.h
    ${CMAKE_BINARY_DIR}/include/npl/npl-flags.h
    ${CMAKE_BINARY_DIR}/include/npl/npl-value.h
    ${CMAKE_BINARY_DIR}/include/npl/npl-gc.h
    ${CMAKE_BINARY_DIR}/share/npl/lib/scheme/base.sld)
  add_custom_command(
    OUTPUT ${NPL_TREE_LINKS}
    DEPENDS ${QBE_BIN} qbe_build npl_runtime npl_runtime_shared npl_runtime_win_slots
            ${NPLI_SOURCES}
    COMMAND ${CMAKE_COMMAND} -E make_directory
            ${CMAKE_BINARY_DIR}/bin ${CMAKE_BINARY_DIR}/libexec/npl
            ${CMAKE_BINARY_DIR}/lib/npl ${CMAKE_BINARY_DIR}/share/npl
            ${CMAKE_BINARY_DIR}/include/npl
    COMMAND ${CMAKE_COMMAND} -E copy_if_different ${QBE_BIN}
            ${CMAKE_BINARY_DIR}/libexec/npl/qbe${CMAKE_EXECUTABLE_SUFFIX}
    COMMAND ${CMAKE_COMMAND} -E copy_if_different ${NPL_RUNTIME_ARCHIVE}
            ${CMAKE_BINARY_DIR}/lib/npl/libnpl_runtime.a
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
            ${CMAKE_BINARY_DIR}/runtime/libnpl_runtime.dll
            ${NPL_RUNTIME_SHARED}
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
            ${CMAKE_BINARY_DIR}/runtime/libnpl_runtime.dll.a
            ${NPL_RUNTIME_IMPLIB}
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
            ${CMAKE_BINARY_DIR}/runtime/npl_runtime_slots.o
            ${NPL_RUNTIME_SLOTS}
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
            ${CMAKE_BINARY_DIR}/runtime/libnpl_runtime.dll
            ${CMAKE_BINARY_DIR}/bin/libnpl_runtime.dll
    COMMAND ${CMAKE_COMMAND} -E copy_if_different ${CMAKE_SOURCE_DIR}/runtime/npl.h
            ${CMAKE_BINARY_DIR}/include/npl/npl.h
    COMMAND ${CMAKE_COMMAND} -E copy_if_different ${CMAKE_SOURCE_DIR}/runtime/npl-flags.h
            ${CMAKE_BINARY_DIR}/include/npl/npl-flags.h
    COMMAND ${CMAKE_COMMAND} -E copy_if_different ${CMAKE_SOURCE_DIR}/runtime/npl-value.h
            ${CMAKE_BINARY_DIR}/include/npl/npl-value.h
    COMMAND ${CMAKE_COMMAND} -E copy_if_different ${CMAKE_SOURCE_DIR}/runtime/npl-gc.h
            ${CMAKE_BINARY_DIR}/include/npl/npl-gc.h
    COMMAND ${CMAKE_COMMAND} -E copy_directory ${CMAKE_SOURCE_DIR}/lib
            ${CMAKE_BINARY_DIR}/share/npl/lib
    COMMAND ${CMAKE_COMMAND} -E copy_directory ${CMAKE_SOURCE_DIR}/src
            ${CMAKE_BINARY_DIR}/share/npl/src
    COMMENT "build tree: install-layout copies (Windows)"
    VERBATIM)
  add_custom_target(npl_tree_layout ALL DEPENDS ${NPL_TREE_LINKS})
  add_dependencies(nplc npl_tree_layout)

  # Build npli.exe (REPL and script runner) on Windows against the shared
  # runtime DLL and core native package DLL so npli -l <ext>.dll and
  # (npl native) share one runtime instance (GC, roots, threads, symbols).
  add_custom_command(
    OUTPUT ${NPLI_BIN}
           ${CMAKE_BINARY_DIR}/bin/libnpl_time.dll
           ${CMAKE_BINARY_DIR}/bin/libnpl_net.dll
           ${CMAKE_BINARY_DIR}/bin/libnpl_fs.dll
           ${CMAKE_BINARY_DIR}/bin/libnpl_readline.dll
           ${CMAKE_BINARY_DIR}/bin/libnpl_arena.dll
    DEPENDS ${NPLC_BIN} ${NPL_TREE_LINKS} ${NPLI_SOURCES} ${NPLI_WRAPPER}
            npl_runtime_shared npl_runtime_win_slots
            npl_time_shared npl_net_shared npl_fs_shared npl_readline_shared npl_arena_shared
    COMMAND ${NPLC_BIN} --native=shared -c ${NPLI_WRAPPER}
            -o ${CMAKE_BINARY_DIR}/repl-win.o
    COMMAND ${CMAKE_C_COMPILER} -o ${NPLI_BIN} ${CMAKE_BINARY_DIR}/repl-win.o
            ${NPL_RUNTIME_SLOTS}
            ${NPL_RUNTIME_IMPLIB}
            -Wl,-u,npl_time_now_prim
            ${CMAKE_BINARY_DIR}/lib/npl/native/libnpl_time.dll.a
            -Wl,-u,npl_net_tcp_listen
            ${CMAKE_BINARY_DIR}/lib/npl/native/libnpl_net.dll.a
            -Wl,-u,npl_fs_stat
            ${CMAKE_BINARY_DIR}/lib/npl/native/libnpl_fs.dll.a
            -Wl,-u,npl_rl_isatty
            ${CMAKE_BINARY_DIR}/lib/npl/native/libnpl_readline.dll.a
            -Wl,-u,npl_arena_create
            ${CMAKE_BINARY_DIR}/lib/npl/native/libnpl_arena.dll.a
            ${NPLC_LINK_LIBS}
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
            ${CMAKE_BINARY_DIR}/lib/npl/native/libnpl_time.dll
            ${CMAKE_BINARY_DIR}/bin/libnpl_time.dll
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
            ${CMAKE_BINARY_DIR}/lib/npl/native/libnpl_net.dll
            ${CMAKE_BINARY_DIR}/bin/libnpl_net.dll
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
            ${CMAKE_BINARY_DIR}/lib/npl/native/libnpl_fs.dll
            ${CMAKE_BINARY_DIR}/bin/libnpl_fs.dll
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
            ${CMAKE_BINARY_DIR}/lib/npl/native/libnpl_readline.dll
            ${CMAKE_BINARY_DIR}/bin/libnpl_readline.dll
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
            ${CMAKE_BINARY_DIR}/lib/npl/native/libnpl_arena.dll
            ${CMAKE_BINARY_DIR}/bin/libnpl_arena.dll
    COMMENT "npli: nplc src/repl/main.scm (Windows shared DLL runtime)"
    VERBATIM)
  # Build-time define-c-struct layouts for core Windows native packages so
  # npli.exe can import (npl time) without invoking clang at runtime.
  set(NPL_STRUCT_CACHE ${CMAKE_BINARY_DIR}/lib/npl/native/c-struct-layouts.meta)
  set(NPL_STRUCT_CACHE_WIN_SRC ${CMAKE_BINARY_DIR}/c-struct-cache-win.scm)
  file(WRITE ${NPL_STRUCT_CACHE_WIN_SRC}
    "(import (scheme base)\n"
    "        (npl time))\n"
    "(define cache-ready #t)\n")
  add_custom_command(
    OUTPUT ${NPL_STRUCT_CACHE}
    DEPENDS ${NPLC_BIN} ${NPL_TREE_LINKS} ${CMAKE_SOURCE_DIR}/lib/npl/time.sld
    COMMAND ${CMAKE_COMMAND} -E make_directory ${CMAKE_BINARY_DIR}/lib/npl/native
    COMMAND ${NPLC_BIN} --emit=c-structs -o ${NPL_STRUCT_CACHE}
            ${NPL_STRUCT_CACHE_WIN_SRC}
    COMMENT "nplc: define-c-struct layout cache (Windows)"
    VERBATIM)
  add_custom_target(npl_c_struct_layouts ALL DEPENDS ${NPL_STRUCT_CACHE})
add_dependencies(npl_c_struct_layouts nplc)

  add_custom_target(npli ALL DEPENDS ${NPLI_BIN}
                    ${CMAKE_BINARY_DIR}/bin/libnpl_time.dll
                    ${CMAKE_BINARY_DIR}/bin/libnpl_net.dll
                    ${CMAKE_BINARY_DIR}/bin/libnpl_fs.dll
                    ${CMAKE_BINARY_DIR}/bin/libnpl_readline.dll
                    ${CMAKE_BINARY_DIR}/bin/libnpl_arena.dll)
  add_dependencies(npli nplc npl_time npl_time_shared
                   npl_net npl_net_shared npl_fs npl_fs_shared npl_readline npl_readline_shared npl_arena npl_arena_shared
                   npl_runtime_shared
                   npl_c_struct_layouts
                   npl_demo_crc32 npl_demo_crc32_static)
  if(TARGET npl_demo_zlib)
    add_dependencies(npli npl_demo_zlib npl_demo_zlib_static)
  endif()
  if(TARGET npl_tls)
    add_dependencies(npli npl_tls npl_tls_static)
  endif()
  if(TARGET npl_sqlite3)
    add_dependencies(npli npl_sqlite3 npl_sqlite3_static)
  endif()
  if(TARGET npl_crypto)
    add_dependencies(npli npl_crypto npl_crypto_static)
  endif()
  if(TARGET npl_unicode)
    add_dependencies(npli npl_unicode npl_unicode_static)
  endif()
  if(TARGET npl_typed_vector)
    add_dependencies(npli npl_typed_vector npl_typed_vector_static)
  endif()

  install(PROGRAMS ${NPLC_BIN} ${NPLI_BIN} DESTINATION bin)
  install(PROGRAMS ${QBE_BIN} DESTINATION libexec/npl)
  install(FILES ${NPL_RUNTIME_ARCHIVE} DESTINATION lib/npl)
  install(FILES ${NPL_STRUCT_CACHE} DESTINATION lib/npl/native)
  install(FILES
    ${CMAKE_SOURCE_DIR}/runtime/npl.h
    ${CMAKE_SOURCE_DIR}/runtime/npl-flags.h
    ${CMAKE_SOURCE_DIR}/runtime/npl-value.h
    ${CMAKE_SOURCE_DIR}/runtime/npl-gc.h
    DESTINATION include/npl)
  install(DIRECTORY ${CMAKE_SOURCE_DIR}/lib/ DESTINATION share/npl/lib)
else()
# Build-time define-c-struct layouts.  The generator imports the core native
# packages once; later imports read this file instead of invoking the host C
# compiler.  Install it beside core.meta so an installed npli needs no cc.
set(NPL_STRUCT_CACHE ${CMAKE_BINARY_DIR}/lib/npl/native/c-struct-layouts.meta)
add_custom_command(
  OUTPUT ${NPL_STRUCT_CACHE}
  DEPENDS ${NPLC_BIN}
          ${CMAKE_SOURCE_DIR}/tools/c-struct-cache.scm
          ${CMAKE_SOURCE_DIR}/lib/npl/time.sld
          ${CMAKE_SOURCE_DIR}/lib/npl/unix.sld
  COMMAND ${CMAKE_COMMAND} -E make_directory ${CMAKE_BINARY_DIR}/lib/npl/native
  COMMAND ${NPLC_BIN} --emit=c-structs -o ${NPL_STRUCT_CACHE}
          ${CMAKE_SOURCE_DIR}/tools/c-struct-cache.scm
  COMMENT "nplc: define-c-struct layout cache"
  VERBATIM)
add_custom_target(npl_c_struct_layouts ALL DEPENDS ${NPL_STRUCT_CACHE})
add_dependencies(npl_c_struct_layouts nplc)

# The build tree mirrors the install layout with links, so build/bin/nplc and
# build/bin/npli resolve tools and libraries exactly as an installation does.
set(NPL_RUNTIME_SHARED ${CMAKE_BINARY_DIR}/lib/npl/libnpl_runtime${CMAKE_SHARED_LIBRARY_SUFFIX})
set(NPL_TREE_LINKS
  ${CMAKE_BINARY_DIR}/libexec/npl/qbe
  ${CMAKE_BINARY_DIR}/lib/npl/libnpl_runtime.a
  ${NPL_RUNTIME_SHARED}
  ${CMAKE_BINARY_DIR}/share/npl/lib
  ${CMAKE_BINARY_DIR}/share/npl/src
  ${CMAKE_BINARY_DIR}/include/npl/npl.h
  ${CMAKE_BINARY_DIR}/include/npl/npl-flags.h
  ${CMAKE_BINARY_DIR}/include/npl/npl-value.h
  ${CMAKE_BINARY_DIR}/include/npl/npl-gc.h)
add_custom_command(
  OUTPUT ${NPL_TREE_LINKS}
  DEPENDS qbe_build npl_runtime npl_runtime_shared
  COMMAND ${CMAKE_COMMAND} -E make_directory
          ${CMAKE_BINARY_DIR}/libexec/npl ${CMAKE_BINARY_DIR}/lib/npl
          ${CMAKE_BINARY_DIR}/share/npl ${CMAKE_BINARY_DIR}/include/npl
  COMMAND ${CMAKE_COMMAND} -E create_symlink ${QBE_BIN}
          ${CMAKE_BINARY_DIR}/libexec/npl/qbe
  COMMAND ${CMAKE_COMMAND} -E create_symlink ${NPL_RUNTIME_ARCHIVE}
          ${CMAKE_BINARY_DIR}/lib/npl/libnpl_runtime.a
  COMMAND ${CMAKE_COMMAND} -E create_symlink
          ${CMAKE_BINARY_DIR}/runtime/libnpl_runtime${CMAKE_SHARED_LIBRARY_SUFFIX}
          ${NPL_RUNTIME_SHARED}
  COMMAND ${CMAKE_COMMAND} -E create_symlink ${CMAKE_SOURCE_DIR}/lib
          ${CMAKE_BINARY_DIR}/share/npl/lib
  COMMAND ${CMAKE_COMMAND} -E create_symlink ${CMAKE_SOURCE_DIR}/src
          ${CMAKE_BINARY_DIR}/share/npl/src
  COMMAND ${CMAKE_COMMAND} -E create_symlink ${CMAKE_SOURCE_DIR}/runtime/npl.h
          ${CMAKE_BINARY_DIR}/include/npl/npl.h
  COMMAND ${CMAKE_COMMAND} -E create_symlink ${CMAKE_SOURCE_DIR}/runtime/npl-flags.h
          ${CMAKE_BINARY_DIR}/include/npl/npl-flags.h
  COMMAND ${CMAKE_COMMAND} -E create_symlink ${CMAKE_SOURCE_DIR}/runtime/npl-value.h
          ${CMAKE_BINARY_DIR}/include/npl/npl-value.h
  COMMAND ${CMAKE_COMMAND} -E create_symlink ${CMAKE_SOURCE_DIR}/runtime/npl-gc.h
          ${CMAKE_BINARY_DIR}/include/npl/npl-gc.h
  COMMENT "build tree: install-layout links"
  VERBATIM)
add_custom_target(npl_tree_layout ALL DEPENDS ${NPL_TREE_LINKS})
add_dependencies(nplc npl_tree_layout)

if(APPLE)
  set(npli_core_libs -lnpl_time -lnpl_unix -lnpl_net -lnpl_fs -lnpl_readline -lnpl_arena)
  set(npli_loader_path "@loader_path")
else()
  set(npli_core_libs -Wl,--no-as-needed -lnpl_time -lnpl_unix -lnpl_net -lnpl_fs -lnpl_readline -lnpl_arena -Wl,--as-needed -ldl -rdynamic)
  set(npli_loader_path "$ORIGIN")
endif()
add_custom_command(
  OUTPUT ${NPLI_BIN}
  DEPENDS ${NPLC_BIN} ${NPL_TREE_LINKS} ${NPLI_SOURCES} ${NPLI_WRAPPER}
          npl_runtime_shared npl_c_struct_layouts npl_time_shared npl_unix_shared npl_net_shared npl_fs_shared npl_readline_shared npl_arena_shared
  COMMAND ${NPLC_BIN} --native=shared -c ${NPLI_WRAPPER} -o ${CMAKE_BINARY_DIR}/repl.o
  COMMAND ${CMAKE_C_COMPILER} -o ${NPLI_BIN} ${CMAKE_BINARY_DIR}/repl.o
          -L${CMAKE_BINARY_DIR}/lib/npl -lnpl_runtime -L${CMAKE_BINARY_DIR}/lib/npl/native
          ${npli_core_libs} -Wl,-rpath,${npli_loader_path}/../lib/npl
          -Wl,-rpath,${npli_loader_path}/../lib/npl/native -lm ${NPL_EXTRA_LINK_FLAGS}
  COMMENT "npli: nplc src/repl/main.scm"
  VERBATIM)
add_custom_target(npli ALL DEPENDS ${NPLI_BIN})
# The gate builds only nplc and npli, so npli also pulls in every native
# artifact that nplc's static or shared link modes need at test time.
add_dependencies(npli nplc npl_time npl_unix npl_net npl_fs npl_readline npl_arena
                 npl_time_shared npl_unix_shared npl_net_shared npl_fs_shared npl_readline_shared npl_arena_shared
                 npl_runtime_shared npl_c_struct_layouts
                 npl_demo_crc32 npl_demo_crc32_static)
if(TARGET npl_demo_zlib)
  add_dependencies(npli npl_demo_zlib npl_demo_zlib_static)
endif()
if(TARGET npl_tls)
  add_dependencies(npli npl_tls npl_tls_static)
endif()
if(TARGET npl_sqlite3)
  add_dependencies(npli npl_sqlite3 npl_sqlite3_static)
endif()
if(TARGET npl_crypto)
  add_dependencies(npli npl_crypto npl_crypto_static)
endif()
if(TARGET npl_unicode)
  add_dependencies(npli npl_unicode npl_unicode_static)
endif()
if(TARGET npl_typed_vector)
  add_dependencies(npli npl_typed_vector npl_typed_vector_static)
endif()

# QBE precise GC roots runtime test: compiles a Scheme helper via nplc -> qbe
# -> C object (renaming $main -> $npl_helper_init) and links it with the C test
# harness. Do NOT link standalone-slots.c: the compiled helper defines the slots.
set(QBE_ROOTS_HELPER_RAW_SSA ${CMAKE_BINARY_DIR}/runtime/qbe_precise_gc_roots_helper.raw.ssa)
set(QBE_ROOTS_HELPER_SSA     ${CMAKE_BINARY_DIR}/runtime/qbe_precise_gc_roots_helper.ssa)
set(QBE_ROOTS_HELPER_STUBS_C ${CMAKE_BINARY_DIR}/runtime/qbe_precise_gc_roots_helper_stubs.c)
set(QBE_ROOTS_HELPER_ASM     ${CMAKE_BINARY_DIR}/runtime/qbe_precise_gc_roots_helper.s)
set(QBE_ROOTS_HELPER_OBJ     ${CMAKE_BINARY_DIR}/runtime/qbe_precise_gc_roots_helper.o)
add_custom_command(
  OUTPUT ${QBE_ROOTS_HELPER_OBJ} ${QBE_ROOTS_HELPER_STUBS_C}
  DEPENDS ${NPLC_BIN} nplc ${QBE_BIN} qbe_build
          ${CMAKE_SOURCE_DIR}/tests/runtime/qbe_precise_gc_roots_helper.scm
  COMMAND ${CMAKE_COMMAND} -E make_directory ${CMAKE_BINARY_DIR}/runtime
  COMMAND ${NPLC_BIN} --emit=ssa --stdlib-root ${CMAKE_SOURCE_DIR}/lib
          -o ${QBE_ROOTS_HELPER_RAW_SSA}
          ${CMAKE_SOURCE_DIR}/tests/runtime/qbe_precise_gc_roots_helper.scm
  COMMAND ${NPLC_BIN} --emit=c-stubs --stdlib-root ${CMAKE_SOURCE_DIR}/lib
          -o ${QBE_ROOTS_HELPER_STUBS_C}
          ${CMAKE_SOURCE_DIR}/tests/runtime/qbe_precise_gc_roots_helper.scm
  COMMAND /bin/sh -c "sed -e 's/export function l \$main(/export function l \$npl_helper_init(/' -e 's/^function l \$_npl_dfn_direct_2d/export function l \$_npl_dfn_direct_2d/' -e 's/^function l \$_npl_dfn_stack_2d/export function l \$_npl_dfn_stack_2d/' -e 's/^function l \$_npl_fn_call_2ddirect_2d/export function l \$_npl_fn_call_2ddirect_2d/' -e 's/^function l \$_npl_fn_direct_2d/export function l \$_npl_fn_direct_2d/' -e 's/^function l \$_npl_fn_escape_2dk_2d/export function l \$_npl_fn_escape_2dk_2d/' \"$1\" > \"$2\"" --
          ${QBE_ROOTS_HELPER_RAW_SSA} ${QBE_ROOTS_HELPER_SSA}
  COMMAND ${QBE_BIN} -o ${QBE_ROOTS_HELPER_ASM} ${QBE_ROOTS_HELPER_SSA}
  COMMAND ${CMAKE_C_COMPILER} -c -o ${QBE_ROOTS_HELPER_OBJ} ${QBE_ROOTS_HELPER_ASM}
  COMMENT "runtime: qbe_precise_gc_roots_helper.o (QBE precise GC roots)"
  VERBATIM)
add_executable(qbe_precise_gc_roots_test
  ${CMAKE_SOURCE_DIR}/tests/runtime/qbe_precise_gc_roots_test.c
  ${QBE_ROOTS_HELPER_STUBS_C}
  ${QBE_ROOTS_HELPER_OBJ}
)
target_include_directories(qbe_precise_gc_roots_test PRIVATE ${CMAKE_SOURCE_DIR}/runtime)
target_link_libraries(qbe_precise_gc_roots_test PRIVATE npl_runtime)
target_compile_options(qbe_precise_gc_roots_test PRIVATE
  -std=c99 -Wall -Wextra -Wpedantic -Wno-unused-parameter -O2 -fno-omit-frame-pointer)
set_target_properties(qbe_precise_gc_roots_test PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/runtime)

install(PROGRAMS ${NPLC_BIN} ${NPLI_BIN} DESTINATION bin)
install(PROGRAMS ${QBE_BIN} DESTINATION libexec/npl)
install(FILES ${NPL_RUNTIME_ARCHIVE} DESTINATION lib/npl)
install(FILES ${NPL_STRUCT_CACHE} DESTINATION lib/npl/native)
# The runtime ABI for C functions called from NPL (docs/ffi.md).
install(FILES
  ${CMAKE_SOURCE_DIR}/runtime/npl.h
  ${CMAKE_SOURCE_DIR}/runtime/npl-flags.h
  ${CMAKE_SOURCE_DIR}/runtime/npl-value.h
  ${CMAKE_SOURCE_DIR}/runtime/npl-gc.h
  DESTINATION include/npl)
install(DIRECTORY ${CMAKE_SOURCE_DIR}/lib/ DESTINATION share/npl/lib)
endif()
