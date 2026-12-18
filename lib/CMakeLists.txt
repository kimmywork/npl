# Native packages.
#
# Every native package is built in both artifact forms: an archive for
# nplc static linking and a shared object for npli and nplc --native=shared.
# Core packages are linked automatically when imported; external packages use
# the same native-package declaration and metadata, so both forms work.
# native.meta is the index the driver reads; core.meta stays for older
# installs and diagnostics.

set(NPL_NATIVE_DIR ${CMAKE_BINARY_DIR}/lib/npl/native)
file(MAKE_DIRECTORY ${NPL_NATIVE_DIR})

if(WIN32)
  set(NPL_CORE_NATIVE_LIBS npl_time npl_net npl_fs npl_readline npl_arena)
else()
  set(NPL_CORE_NATIVE_LIBS npl_time npl_unix npl_net npl_fs npl_readline npl_arena)
endif()

file(WRITE ${NPL_NATIVE_DIR}/native.meta "(native-packages\n")
macro(npl_native_meta name tier)
  set(_npl_system "")
  foreach(_npl_lib ${ARGN})
    string(APPEND _npl_system " \"${_npl_lib}\"")
  endforeach()
  file(APPEND ${NPL_NATIVE_DIR}/native.meta
    "  (native-package \"${name}\" ${tier} \"lib${name}${CMAKE_STATIC_LIBRARY_SUFFIX}\" \"lib${name}${CMAKE_SHARED_LIBRARY_SUFFIX}\" (${_npl_system}))\n")
endmacro()

# Core packages may call runtime helpers; their shared form depends on the
# one shared runtime rather than exporting a second copy.
function(npl_core_shared name)
  set_target_properties(${name}_shared PROPERTIES
    PREFIX "lib"
    OUTPUT_NAME ${name}
    LIBRARY_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
    RUNTIME_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
    ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
  target_link_libraries(${name}_shared PRIVATE npl_runtime_shared)
  if(WIN32)
    target_link_options(${name}_shared PRIVATE -Wl,--export-all-symbols)
  elseif(APPLE)
    set_target_properties(${name}_shared PROPERTIES
      BUILD_RPATH "${CMAKE_BINARY_DIR}/runtime"
      INSTALL_RPATH "@loader_path/..")
  else()
    set_target_properties(${name}_shared PROPERTIES
      BUILD_RPATH "${CMAKE_BINARY_DIR}/runtime"
      INSTALL_RPATH "$ORIGIN/..")
  endif()
endfunction()

add_library(npl_time_objects OBJECT
  ${CMAKE_CURRENT_SOURCE_DIR}/npl/time/native/time.c
)
target_include_directories(npl_time_objects PRIVATE ${CMAKE_SOURCE_DIR}/runtime)
set_target_properties(npl_time_objects PROPERTIES POSITION_INDEPENDENT_CODE ON)

add_library(npl_time STATIC $<TARGET_OBJECTS:npl_time_objects>)
set_target_properties(npl_time PROPERTIES
  ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
add_library(npl_time_shared SHARED $<TARGET_OBJECTS:npl_time_objects>)
npl_core_shared(npl_time)
npl_native_meta(npl_time core)

add_library(npl_net_objects OBJECT
  ${CMAKE_CURRENT_SOURCE_DIR}/npl/net/native/net.c
  ${CMAKE_CURRENT_SOURCE_DIR}/npl/net/native/poll_set.c
)
target_include_directories(npl_net_objects PRIVATE ${CMAKE_SOURCE_DIR}/runtime)
set_target_properties(npl_net_objects PROPERTIES POSITION_INDEPENDENT_CODE ON)

add_library(npl_net STATIC $<TARGET_OBJECTS:npl_net_objects>)
set_target_properties(npl_net PROPERTIES
  ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
add_library(npl_net_shared SHARED $<TARGET_OBJECTS:npl_net_objects>)
npl_core_shared(npl_net)
if(WIN32)
  target_link_libraries(npl_net PUBLIC ws2_32)
  target_link_libraries(npl_net_shared PRIVATE ws2_32)
  npl_native_meta(npl_net core ws2_32)
else()
  npl_native_meta(npl_net core)
endif()

add_library(npl_fs_objects OBJECT
  ${CMAKE_CURRENT_SOURCE_DIR}/npl/fs/native/fs.c
)
target_include_directories(npl_fs_objects PRIVATE ${CMAKE_SOURCE_DIR}/runtime)
set_target_properties(npl_fs_objects PROPERTIES POSITION_INDEPENDENT_CODE ON)

add_library(npl_fs STATIC $<TARGET_OBJECTS:npl_fs_objects>)
set_target_properties(npl_fs PROPERTIES
  ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
add_library(npl_fs_shared SHARED $<TARGET_OBJECTS:npl_fs_objects>)
npl_core_shared(npl_fs)
npl_native_meta(npl_fs core)

add_library(npl_readline_objects OBJECT
  ${CMAKE_CURRENT_SOURCE_DIR}/npl/readline/native/readline.c
)
target_include_directories(npl_readline_objects PRIVATE ${CMAKE_SOURCE_DIR}/runtime)
set_target_properties(npl_readline_objects PROPERTIES POSITION_INDEPENDENT_CODE ON)

add_library(npl_readline STATIC $<TARGET_OBJECTS:npl_readline_objects>)
set_target_properties(npl_readline PROPERTIES
  ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
add_library(npl_readline_shared SHARED $<TARGET_OBJECTS:npl_readline_objects>)
npl_core_shared(npl_readline)
npl_native_meta(npl_readline core)

add_library(npl_arena_objects OBJECT
  ${CMAKE_CURRENT_SOURCE_DIR}/npl/alloc/native/arena.c
)
target_include_directories(npl_arena_objects PRIVATE ${CMAKE_SOURCE_DIR}/runtime)
set_target_properties(npl_arena_objects PROPERTIES POSITION_INDEPENDENT_CODE ON)

add_library(npl_arena STATIC $<TARGET_OBJECTS:npl_arena_objects>)
set_target_properties(npl_arena PROPERTIES
  ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
add_library(npl_arena_shared SHARED $<TARGET_OBJECTS:npl_arena_objects>)
npl_core_shared(npl_arena)
npl_native_meta(npl_arena core)

if(NOT WIN32)
  add_library(npl_unix_objects OBJECT
    ${CMAKE_CURRENT_SOURCE_DIR}/npl/unix/native/unix.c
  )
  target_include_directories(npl_unix_objects PRIVATE ${CMAKE_SOURCE_DIR}/runtime)
  set_target_properties(npl_unix_objects PROPERTIES POSITION_INDEPENDENT_CODE ON)

  add_library(npl_unix STATIC $<TARGET_OBJECTS:npl_unix_objects>)
  add_library(npl_unix_shared SHARED $<TARGET_OBJECTS:npl_unix_objects>)
  set_target_properties(npl_unix PROPERTIES
    ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
  npl_core_shared(npl_unix)
  npl_native_meta(npl_unix core)
endif()

# External samples: no runtime link.  Their shared objects can be loaded by
# (npl native), or linked by nplc --native=shared; their archives let
# nplc --native=static produce a self-contained executable.
add_library(npl_demo_crc32_objects OBJECT
  ${CMAKE_CURRENT_SOURCE_DIR}/npl/demo/crc32/native/crc32.c
)
target_include_directories(npl_demo_crc32_objects PRIVATE ${CMAKE_SOURCE_DIR}/runtime)
set_target_properties(npl_demo_crc32_objects PROPERTIES POSITION_INDEPENDENT_CODE ON)

add_library(npl_demo_crc32_static STATIC $<TARGET_OBJECTS:npl_demo_crc32_objects>)
set_target_properties(npl_demo_crc32_static PROPERTIES
  PREFIX "lib"
  OUTPUT_NAME npl_demo_crc32
  ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
add_library(npl_demo_crc32 SHARED $<TARGET_OBJECTS:npl_demo_crc32_objects>)
set_target_properties(npl_demo_crc32 PROPERTIES
  PREFIX "lib"
  OUTPUT_NAME npl_demo_crc32
  LIBRARY_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
  RUNTIME_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
  ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
if(WIN32)
  target_link_libraries(npl_demo_crc32 PRIVATE npl_runtime_shared)
  target_link_options(npl_demo_crc32 PRIVATE -Wl,--export-all-symbols)
endif()
npl_native_meta(npl_demo_crc32 external)

# External zlib sample.  zlib is optional: when the development files are
# not present, only this package is skipped.
find_package(ZLIB QUIET)
if(ZLIB_FOUND)
  add_library(npl_demo_zlib_objects OBJECT
    ${CMAKE_CURRENT_SOURCE_DIR}/npl/demo/zlib/native/zlib.c
  )
  target_include_directories(npl_demo_zlib_objects PRIVATE ${CMAKE_SOURCE_DIR}/runtime)
  set_target_properties(npl_demo_zlib_objects PROPERTIES POSITION_INDEPENDENT_CODE ON)

  add_library(npl_demo_zlib_static STATIC $<TARGET_OBJECTS:npl_demo_zlib_objects>)
  target_link_libraries(npl_demo_zlib_static PUBLIC ZLIB::ZLIB)
  set_target_properties(npl_demo_zlib_static PROPERTIES
    PREFIX "lib"
    OUTPUT_NAME npl_demo_zlib
    ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
  add_library(npl_demo_zlib SHARED $<TARGET_OBJECTS:npl_demo_zlib_objects>)
  target_link_libraries(npl_demo_zlib PRIVATE ZLIB::ZLIB)
  if(WIN32)
    target_link_libraries(npl_demo_zlib PRIVATE npl_runtime_shared)
    target_link_options(npl_demo_zlib PRIVATE -Wl,--export-all-symbols)
  endif()
  set_target_properties(npl_demo_zlib PROPERTIES
    PREFIX "lib"
    OUTPUT_NAME npl_demo_zlib
    LIBRARY_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
    RUNTIME_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
    ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
  install(TARGETS npl_demo_zlib npl_demo_zlib_static
    RUNTIME DESTINATION bin
    ARCHIVE DESTINATION lib/npl/native
    LIBRARY DESTINATION lib/npl/native)
  npl_native_meta(npl_demo_zlib external z)
endif()

# External TLS package backed by Mbed TLS 3.6 LTS (or zero-dep stub when OFF).
if(NPL_ENABLE_TLS)
  find_package(MbedTLS 3.6 QUIET)
  set(_npl_tls_bundled OFF)
  if(MbedTLS_FOUND)
    set(_npl_tls_mbed_targets MbedTLS::mbedtls MbedTLS::mbedx509 MbedTLS::mbedcrypto)
  else()
    include(FetchContent)
    set(ENABLE_TESTING OFF CACHE BOOL "" FORCE)
    set(ENABLE_PROGRAMS OFF CACHE BOOL "" FORCE)
    set(USE_STATIC_MBEDTLS_LIBRARY ON CACHE BOOL "" FORCE)
    set(USE_SHARED_MBEDTLS_LIBRARY OFF CACHE BOOL "" FORCE)
    set(MBEDTLS_FATAL_WARNINGS OFF CACHE BOOL "" FORCE)
    set(_saved_pic ${CMAKE_POSITION_INDEPENDENT_CODE})
    set(CMAKE_POSITION_INDEPENDENT_CODE ON)
    set(_mbedtls_fetch_extra)
    if(CMAKE_VERSION VERSION_GREATER_EQUAL "3.24")
      list(APPEND _mbedtls_fetch_extra DOWNLOAD_EXTRACT_TIMESTAMP TRUE)
    endif()
    if(CMAKE_VERSION VERSION_GREATER_EQUAL "3.28")
      list(APPEND _mbedtls_fetch_extra EXCLUDE_FROM_ALL)
    endif()
    set(INSTALL_MBEDTLS_HEADERS OFF CACHE BOOL "" FORCE)
    FetchContent_Declare(
      mbedtls
      URL https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-3.6.3/mbedtls-3.6.3.tar.bz2
      URL_HASH SHA256=64cd73842cdc05e101172f7b437c65e7312e476206e1dbfd644433d11bc56327
      ${_mbedtls_fetch_extra}
    )
    FetchContent_MakeAvailable(mbedtls)
    set(CMAKE_POSITION_INDEPENDENT_CODE ${_saved_pic})
    set(_npl_tls_mbed_targets mbedtls mbedx509 mbedcrypto)
    set(_npl_tls_bundled ON)
  endif()

  add_library(npl_tls_objects OBJECT
    ${CMAKE_CURRENT_SOURCE_DIR}/npl/tls/native/tls.c
    ${CMAKE_CURRENT_SOURCE_DIR}/npl/tls/native/tls_engine.c
  )
  target_include_directories(npl_tls_objects PRIVATE ${CMAKE_SOURCE_DIR}/runtime)
  target_link_libraries(npl_tls_objects PRIVATE ${_npl_tls_mbed_targets})
  set_target_properties(npl_tls_objects PROPERTIES POSITION_INDEPENDENT_CODE ON)

  add_library(npl_tls SHARED $<TARGET_OBJECTS:npl_tls_objects>)
  target_link_libraries(npl_tls PRIVATE ${_npl_tls_mbed_targets})
  if(WIN32)
    target_link_libraries(npl_tls PRIVATE crypt32 bcrypt npl_runtime_shared)
    target_link_options(npl_tls PRIVATE -Wl,--export-all-symbols)
  else()
    target_link_libraries(npl_tls PRIVATE pthread npl_runtime_shared)
  endif()
  set_target_properties(npl_tls PROPERTIES
    PREFIX "lib"
    OUTPUT_NAME npl_tls
    LIBRARY_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
    RUNTIME_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
    ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})

  if(_npl_tls_bundled)
    add_library(npl_tls_raw_static STATIC $<TARGET_OBJECTS:npl_tls_objects>)
    set(_npl_tls_archive ${NPL_NATIVE_DIR}/libnpl_tls${CMAKE_STATIC_LIBRARY_SUFFIX})
    set(_npl_tls_merge_targets npl_tls_raw_static mbedtls mbedx509 mbedcrypto)
    if(TARGET everest)
      list(APPEND _npl_tls_merge_targets everest)
    endif()
    if(TARGET p256m)
      list(APPEND _npl_tls_merge_targets p256m)
    endif()
    set(_npl_tls_merge_libs "")
    foreach(_t IN LISTS _npl_tls_merge_targets)
      list(APPEND _npl_tls_merge_libs "$<TARGET_FILE:${_t}>")
    endforeach()
    add_custom_command(
      OUTPUT ${_npl_tls_archive}
      DEPENDS ${_npl_tls_merge_targets}
      COMMAND ${CMAKE_COMMAND}
        -DOUT=${_npl_tls_archive}
        -DAR=${CMAKE_AR}
        -DAPPLE=$<BOOL:${APPLE}>
        "-DLIBS=${_npl_tls_merge_libs}"
        -P ${CMAKE_SOURCE_DIR}/cmake/MergeArchives.cmake
      COMMENT "Bundling self-contained libnpl_tls.a (Mbed TLS 3.6)"
      VERBATIM
    )
    add_custom_target(npl_tls_static ALL DEPENDS ${_npl_tls_archive})
    install(TARGETS npl_tls
      RUNTIME DESTINATION bin
      ARCHIVE DESTINATION lib/npl/native
      LIBRARY DESTINATION lib/npl/native)
    install(FILES ${_npl_tls_archive} DESTINATION lib/npl/native)
    if(WIN32)
      npl_native_meta(npl_tls external crypt32 bcrypt)
    else()
      npl_native_meta(npl_tls external)
    endif()
  else()
    add_library(npl_tls_static STATIC $<TARGET_OBJECTS:npl_tls_objects>)
    target_link_libraries(npl_tls_static PUBLIC ${_npl_tls_mbed_targets})
    set_target_properties(npl_tls_static PROPERTIES
      PREFIX "lib"
      OUTPUT_NAME npl_tls
      ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
    install(TARGETS npl_tls npl_tls_static
      RUNTIME DESTINATION bin
      ARCHIVE DESTINATION lib/npl/native
      LIBRARY DESTINATION lib/npl/native)
    if(WIN32)
      npl_native_meta(npl_tls external mbedtls mbedx509 mbedcrypto crypt32 bcrypt)
    else()
      npl_native_meta(npl_tls external mbedtls mbedx509 mbedcrypto)
    endif()
  endif()
else()
  add_library(npl_tls_objects OBJECT
    ${CMAKE_CURRENT_SOURCE_DIR}/npl/tls/native/tls_stub.c
  )
  target_include_directories(npl_tls_objects PRIVATE ${CMAKE_SOURCE_DIR}/runtime)
  set_target_properties(npl_tls_objects PROPERTIES POSITION_INDEPENDENT_CODE ON)

  add_library(npl_tls_static STATIC $<TARGET_OBJECTS:npl_tls_objects>)
  set_target_properties(npl_tls_static PROPERTIES
    PREFIX "lib"
    OUTPUT_NAME npl_tls
    ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
  add_library(npl_tls SHARED $<TARGET_OBJECTS:npl_tls_objects>)
  set_target_properties(npl_tls PROPERTIES
    PREFIX "lib"
    OUTPUT_NAME npl_tls
    LIBRARY_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
    RUNTIME_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
    ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
  if(WIN32)
    target_link_libraries(npl_tls PRIVATE npl_runtime_shared)
    target_link_options(npl_tls PRIVATE -Wl,--export-all-symbols)
  endif()
  install(TARGETS npl_tls npl_tls_static
    RUNTIME DESTINATION bin
    ARCHIVE DESTINATION lib/npl/native
    LIBRARY DESTINATION lib/npl/native)
  npl_native_meta(npl_tls external)
endif()


# External SQLite3 DBI package backed by bundled SQLite3 amalgamation
# (zero external runtime dependencies; or stub when NPL_ENABLE_SQLITE3=OFF).
if(NPL_ENABLE_SQLITE3)
  include(FetchContent)
  set(_sqlite3_fetch_extra)
  if(CMAKE_VERSION VERSION_GREATER_EQUAL "3.24")
    list(APPEND _sqlite3_fetch_extra DOWNLOAD_EXTRACT_TIMESTAMP TRUE)
  endif()
  FetchContent_Declare(
    sqlite3_amalgamation
    URL https://www.sqlite.org/2025/sqlite-amalgamation-3490100.zip
    URL_HASH SHA256=6cebd1d8403fc58c30e93939b246f3e6e58d0765a5cd50546f16c00fd805d2c3
    ${_sqlite3_fetch_extra}
  )
  FetchContent_MakeAvailable(sqlite3_amalgamation)

  set(_sqlite3_c ${sqlite3_amalgamation_SOURCE_DIR}/sqlite3.c)
  set_source_files_properties(${_sqlite3_c} PROPERTIES COMPILE_OPTIONS "-w")

  add_library(npl_sqlite3_objects OBJECT
    ${_sqlite3_c}
    ${CMAKE_CURRENT_SOURCE_DIR}/npl/dbi/native/sqlite3_bridge.c
  )
  target_include_directories(npl_sqlite3_objects PRIVATE
    ${CMAKE_SOURCE_DIR}/runtime
    ${sqlite3_amalgamation_SOURCE_DIR}
  )
  target_compile_definitions(npl_sqlite3_objects PRIVATE
    SQLITE_THREADSAFE=1
    SQLITE_OMIT_LOAD_EXTENSION=1
    SQLITE_DEFAULT_FOREIGN_KEYS=1
  )
  set_target_properties(npl_sqlite3_objects PROPERTIES POSITION_INDEPENDENT_CODE ON)

  add_library(npl_sqlite3_static STATIC $<TARGET_OBJECTS:npl_sqlite3_objects>)
  set_target_properties(npl_sqlite3_static PROPERTIES
    PREFIX "lib"
    OUTPUT_NAME npl_sqlite3
    ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})

  add_library(npl_sqlite3 SHARED $<TARGET_OBJECTS:npl_sqlite3_objects>)
  set_target_properties(npl_sqlite3 PROPERTIES
    PREFIX "lib"
    OUTPUT_NAME npl_sqlite3
    LIBRARY_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
    RUNTIME_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
    ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
  if(WIN32)
    target_link_libraries(npl_sqlite3 PRIVATE npl_runtime_shared)
    target_link_options(npl_sqlite3 PRIVATE -Wl,--export-all-symbols)
  elseif(APPLE)
    target_link_libraries(npl_sqlite3 PRIVATE pthread m npl_runtime_shared)
    set_target_properties(npl_sqlite3 PROPERTIES
      BUILD_RPATH "${CMAKE_BINARY_DIR}/runtime"
      INSTALL_RPATH "@loader_path/..")
  else()
    target_link_libraries(npl_sqlite3 PRIVATE pthread m npl_runtime_shared)
    set_target_properties(npl_sqlite3 PROPERTIES
      BUILD_RPATH "${CMAKE_BINARY_DIR}/runtime"
      INSTALL_RPATH "$ORIGIN/..")
  endif()
  install(TARGETS npl_sqlite3 npl_sqlite3_static
    RUNTIME DESTINATION bin
    ARCHIVE DESTINATION lib/npl/native
    LIBRARY DESTINATION lib/npl/native)
  if(WIN32)
    npl_native_meta(npl_sqlite3 external)
  else()
    npl_native_meta(npl_sqlite3 external pthread)
  endif()
else()
  add_library(npl_sqlite3_objects OBJECT
    ${CMAKE_CURRENT_SOURCE_DIR}/npl/dbi/native/sqlite3_stub.c
  )
  target_include_directories(npl_sqlite3_objects PRIVATE ${CMAKE_SOURCE_DIR}/runtime)
  set_target_properties(npl_sqlite3_objects PROPERTIES POSITION_INDEPENDENT_CODE ON)

  add_library(npl_sqlite3_static STATIC $<TARGET_OBJECTS:npl_sqlite3_objects>)
  set_target_properties(npl_sqlite3_static PROPERTIES
    PREFIX "lib"
    OUTPUT_NAME npl_sqlite3
    ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
  add_library(npl_sqlite3 SHARED $<TARGET_OBJECTS:npl_sqlite3_objects>)
  set_target_properties(npl_sqlite3 PROPERTIES
    PREFIX "lib"
    OUTPUT_NAME npl_sqlite3
    LIBRARY_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
    RUNTIME_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
    ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
  if(WIN32)
    target_link_libraries(npl_sqlite3 PRIVATE npl_runtime_shared)
    target_link_options(npl_sqlite3 PRIVATE -Wl,--export-all-symbols)
  elseif(APPLE)
    target_link_libraries(npl_sqlite3 PRIVATE npl_runtime_shared)
    set_target_properties(npl_sqlite3 PROPERTIES
      BUILD_RPATH "${CMAKE_BINARY_DIR}/runtime"
      INSTALL_RPATH "@loader_path/..")
  else()
    target_link_libraries(npl_sqlite3 PRIVATE npl_runtime_shared)
    set_target_properties(npl_sqlite3 PROPERTIES
      BUILD_RPATH "${CMAKE_BINARY_DIR}/runtime"
      INSTALL_RPATH "$ORIGIN/..")
  endif()
  install(TARGETS npl_sqlite3 npl_sqlite3_static
    RUNTIME DESTINATION bin
    ARCHIVE DESTINATION lib/npl/native
    LIBRARY DESTINATION lib/npl/native)
  npl_native_meta(npl_sqlite3 external)
endif()

# External crypto package backed by Mbed TLS 3.6 + RFC 8032 Ed25519 + RFC 9106 Argon2id.

if(NPL_ENABLE_TLS)
  add_library(npl_crypto_objects OBJECT
    ${CMAKE_CURRENT_SOURCE_DIR}/npl/crypto/native/crypto.c
    ${CMAKE_CURRENT_SOURCE_DIR}/npl/crypto/native/crypto_ed25519.c
    ${CMAKE_CURRENT_SOURCE_DIR}/npl/crypto/native/crypto_argon2id.c
  )
  target_include_directories(npl_crypto_objects PRIVATE ${CMAKE_SOURCE_DIR}/runtime)
  target_link_libraries(npl_crypto_objects PRIVATE ${_npl_tls_mbed_targets})
  set_target_properties(npl_crypto_objects PROPERTIES POSITION_INDEPENDENT_CODE ON)

  add_library(npl_crypto SHARED $<TARGET_OBJECTS:npl_crypto_objects>)
  target_link_libraries(npl_crypto PRIVATE ${_npl_tls_mbed_targets})
  if(WIN32)
    target_link_libraries(npl_crypto PRIVATE crypt32 bcrypt npl_runtime_shared)
    target_link_options(npl_crypto PRIVATE -Wl,--export-all-symbols)
  else()
    target_link_libraries(npl_crypto PRIVATE pthread npl_runtime_shared)
  endif()
  set_target_properties(npl_crypto PROPERTIES
    PREFIX "lib"
    OUTPUT_NAME npl_crypto
    LIBRARY_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
    RUNTIME_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
    ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})

  if(_npl_tls_bundled)
    add_library(npl_crypto_raw_static STATIC $<TARGET_OBJECTS:npl_crypto_objects>)
    set(_npl_crypto_archive ${NPL_NATIVE_DIR}/libnpl_crypto${CMAKE_STATIC_LIBRARY_SUFFIX})
    set(_npl_crypto_merge_targets npl_crypto_raw_static mbedx509 mbedcrypto)
    if(TARGET everest)
      list(APPEND _npl_crypto_merge_targets everest)
    endif()
    if(TARGET p256m)
      list(APPEND _npl_crypto_merge_targets p256m)
    endif()
    set(_npl_crypto_merge_libs "")
    foreach(_t IN LISTS _npl_crypto_merge_targets)
      list(APPEND _npl_crypto_merge_libs "$<TARGET_FILE:${_t}>")
    endforeach()
    add_custom_command(
      OUTPUT ${_npl_crypto_archive}
      DEPENDS ${_npl_crypto_merge_targets}
      COMMAND ${CMAKE_COMMAND}
        -DOUT=${_npl_crypto_archive}
        -DAR=${CMAKE_AR}
        -DAPPLE=$<BOOL:${APPLE}>
        "-DLIBS=${_npl_crypto_merge_libs}"
        -P ${CMAKE_SOURCE_DIR}/cmake/MergeArchives.cmake
      COMMENT "Bundling self-contained libnpl_crypto.a (Mbed TLS 3.6)"
      VERBATIM
    )
    add_custom_target(npl_crypto_static ALL DEPENDS ${_npl_crypto_archive})
    install(TARGETS npl_crypto
      RUNTIME DESTINATION bin
      ARCHIVE DESTINATION lib/npl/native
      LIBRARY DESTINATION lib/npl/native)
    install(FILES ${_npl_crypto_archive} DESTINATION lib/npl/native)
    if(WIN32)
      npl_native_meta(npl_crypto external crypt32 bcrypt)
    else()
      npl_native_meta(npl_crypto external)
    endif()
  else()
    add_library(npl_crypto_static STATIC $<TARGET_OBJECTS:npl_crypto_objects>)
    target_link_libraries(npl_crypto_static PUBLIC ${_npl_tls_mbed_targets})
    set_target_properties(npl_crypto_static PROPERTIES
      PREFIX "lib"
      OUTPUT_NAME npl_crypto
      ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
    install(TARGETS npl_crypto npl_crypto_static
      RUNTIME DESTINATION bin
      ARCHIVE DESTINATION lib/npl/native
      LIBRARY DESTINATION lib/npl/native)
    npl_native_meta(npl_crypto external mbedx509 mbedcrypto)
  endif()
else()
  add_library(npl_crypto_objects OBJECT
    ${CMAKE_CURRENT_SOURCE_DIR}/npl/crypto/native/crypto_stub.c
  )
  target_include_directories(npl_crypto_objects PRIVATE ${CMAKE_SOURCE_DIR}/runtime)
  set_target_properties(npl_crypto_objects PROPERTIES POSITION_INDEPENDENT_CODE ON)
  add_library(npl_crypto_static STATIC $<TARGET_OBJECTS:npl_crypto_objects>)
  set_target_properties(npl_crypto_static PROPERTIES
    PREFIX "lib"
    OUTPUT_NAME npl_crypto
    ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
  add_library(npl_crypto SHARED $<TARGET_OBJECTS:npl_crypto_objects>)
  if(WIN32)
    target_link_libraries(npl_crypto PRIVATE npl_runtime_shared)
    target_link_options(npl_crypto PRIVATE -Wl,--export-all-symbols)
  endif()
  set_target_properties(npl_crypto PROPERTIES
    PREFIX "lib"
    OUTPUT_NAME npl_crypto
    LIBRARY_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
    RUNTIME_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
    ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
  install(TARGETS npl_crypto npl_crypto_static
    RUNTIME DESTINATION bin
    ARCHIVE DESTINATION lib/npl/native
    LIBRARY DESTINATION lib/npl/native)
  npl_native_meta(npl_crypto external)
endif()

# External Unicode normalization/properties package (zero external dependencies).
add_library(npl_unicode_objects OBJECT
  ${CMAKE_CURRENT_SOURCE_DIR}/npl/unicode/native/unicode_norm.c
)
target_include_directories(npl_unicode_objects PRIVATE ${CMAKE_SOURCE_DIR}/runtime)
set_target_properties(npl_unicode_objects PROPERTIES POSITION_INDEPENDENT_CODE ON)

add_library(npl_unicode_static STATIC $<TARGET_OBJECTS:npl_unicode_objects>)
set_target_properties(npl_unicode_static PROPERTIES
  PREFIX "lib"
  OUTPUT_NAME npl_unicode
  ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
add_library(npl_unicode SHARED $<TARGET_OBJECTS:npl_unicode_objects>)
if(WIN32)
  target_link_libraries(npl_unicode PRIVATE npl_runtime_shared)
  target_link_options(npl_unicode PRIVATE -Wl,--export-all-symbols)
else()
  target_link_libraries(npl_unicode PRIVATE npl_runtime_shared)
endif()
set_target_properties(npl_unicode PROPERTIES
  PREFIX "lib"
  OUTPUT_NAME npl_unicode
  LIBRARY_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
  RUNTIME_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
  ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
install(TARGETS npl_unicode npl_unicode_static
  RUNTIME DESTINATION bin
  ARCHIVE DESTINATION lib/npl/native
  LIBRARY DESTINATION lib/npl/native)
npl_native_meta(npl_unicode external)

# External typed-vector native package (compact contiguous numeric buffer ops).
add_library(npl_typed_vector_objects OBJECT
  ${CMAKE_CURRENT_SOURCE_DIR}/npl/data/native/typed_vector.c
)
target_include_directories(npl_typed_vector_objects PRIVATE ${CMAKE_SOURCE_DIR}/runtime)
set_target_properties(npl_typed_vector_objects PROPERTIES POSITION_INDEPENDENT_CODE ON)

add_library(npl_typed_vector_static STATIC $<TARGET_OBJECTS:npl_typed_vector_objects>)
set_target_properties(npl_typed_vector_static PROPERTIES
  PREFIX "lib"
  OUTPUT_NAME npl_typed_vector
  ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
add_library(npl_typed_vector SHARED $<TARGET_OBJECTS:npl_typed_vector_objects>)
if(WIN32)
  target_link_libraries(npl_typed_vector PRIVATE npl_runtime_shared)
  target_link_options(npl_typed_vector PRIVATE -Wl,--export-all-symbols)
else()
  target_link_libraries(npl_typed_vector PRIVATE npl_runtime_shared)
endif()
set_target_properties(npl_typed_vector PROPERTIES
  PREFIX "lib"
  OUTPUT_NAME npl_typed_vector
  LIBRARY_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
  RUNTIME_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
  ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
install(TARGETS npl_typed_vector npl_typed_vector_static
  RUNTIME DESTINATION bin
  ARCHIVE DESTINATION lib/npl/native
  LIBRARY DESTINATION lib/npl/native)
npl_native_meta(npl_typed_vector external)

file(APPEND ${NPL_NATIVE_DIR}/native.meta ")\n")

# nplc reads these beside libnpl_runtime.a.
if(WIN32)
  file(WRITE ${NPL_NATIVE_DIR}/core.meta
    "(core-native \"npl_time\")\n(core-native \"npl_net\")\n(core-native \"npl_fs\")\n(core-native \"npl_readline\")\n(core-native \"npl_arena\")\n")
  install(TARGETS npl_time npl_time_shared npl_net npl_net_shared npl_fs npl_fs_shared npl_readline npl_readline_shared npl_arena npl_arena_shared
          npl_demo_crc32 npl_demo_crc32_static
    RUNTIME DESTINATION bin
    ARCHIVE DESTINATION lib/npl/native
    LIBRARY DESTINATION lib/npl/native)
else()
  file(WRITE ${NPL_NATIVE_DIR}/core.meta
    "(core-native \"npl_time\")\n(core-native \"npl_unix\")\n(core-native \"npl_net\")\n(core-native \"npl_fs\")\n(core-native \"npl_readline\")\n(core-native \"npl_arena\")\n")
  install(TARGETS npl_time npl_time_shared npl_unix npl_unix_shared
          npl_net npl_net_shared npl_fs npl_fs_shared npl_readline npl_readline_shared npl_arena npl_arena_shared
          npl_demo_crc32 npl_demo_crc32_static
    ARCHIVE DESTINATION lib/npl/native
    LIBRARY DESTINATION lib/npl/native)
endif()
install(FILES ${NPL_NATIVE_DIR}/core.meta ${NPL_NATIVE_DIR}/native.meta
  DESTINATION lib/npl/native)
