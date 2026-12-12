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
  set(NPL_CORE_NATIVE_LIBS npl_time npl_net npl_fs)
else()
  set(NPL_CORE_NATIVE_LIBS npl_time npl_unix npl_net npl_fs)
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

# External GPU UI native package (npl_ui).
# Optional: built when wgpu-native v29.0.1.1 is present under .cache/wgpu-native
# (fetched via tools/fetch_wgpu_native.ps1 or tools/fetch_wgpu_native.sh) or
# pointed to by -DNPL_WGPU_NATIVE_DIR=<dir>.
option(NPL_ENABLE_UI "Build optional GPU UI native package (npl_ui)" ON)
set(NPL_WGPU_NATIVE_VERSION "v29.0.1.1" CACHE STRING "wgpu-native release tag")
if(NPL_ENABLE_UI)
  if(NOT NPL_WGPU_NATIVE_DIR)
    if(WIN32)
      if(MSVC)
        set(_npl_wgpu_target "windows-x86_64-msvc")
      else()
        set(_npl_wgpu_target "windows-x86_64-gnu")
      endif()
    elseif(APPLE)
      if(CMAKE_SYSTEM_PROCESSOR MATCHES "arm64|aarch64")
        set(_npl_wgpu_target "macos-aarch64")
      else()
        set(_npl_wgpu_target "macos-x86_64")
      endif()
    else()
      if(CMAKE_SYSTEM_PROCESSOR MATCHES "aarch64|arm64")
        set(_npl_wgpu_target "linux-aarch64")
      else()
        set(_npl_wgpu_target "linux-x86_64")
      endif()
    endif()
    set(_npl_wgpu_default "${CMAKE_SOURCE_DIR}/.cache/wgpu-native/${NPL_WGPU_NATIVE_VERSION}/${_npl_wgpu_target}")
    if(EXISTS "${_npl_wgpu_default}/include/webgpu/webgpu.h")
      set(NPL_WGPU_NATIVE_DIR "${_npl_wgpu_default}")
    endif()
  endif()

  if(NPL_WGPU_NATIVE_DIR AND EXISTS "${NPL_WGPU_NATIVE_DIR}/include/webgpu/webgpu.h")
    set(_npl_ui_sources
      ${CMAKE_CURRENT_SOURCE_DIR}/npl/ui/native/ui_handles.c
      ${CMAKE_CURRENT_SOURCE_DIR}/npl/ui/native/ui_gpu_wgpu.c
      ${CMAKE_CURRENT_SOURCE_DIR}/npl/ui/native/ui_image_registry.c
      ${CMAKE_CURRENT_SOURCE_DIR}/npl/ui/native/ui_gpu_pipelines.c
      ${CMAKE_CURRENT_SOURCE_DIR}/npl/ui/native/ui_gpu_cmds.c
      ${CMAKE_CURRENT_SOURCE_DIR}/npl/ui/native/ui_gpu_glass.c
      ${CMAKE_CURRENT_SOURCE_DIR}/npl/ui/native/ui_material.c
      ${CMAKE_CURRENT_SOURCE_DIR}/npl/ui/native/ui_layout.c
      ${CMAKE_CURRENT_SOURCE_DIR}/npl/ui/native/ui_scene.c
      ${CMAKE_CURRENT_SOURCE_DIR}/npl/ui/native/ui_text.c
      ${CMAKE_CURRENT_SOURCE_DIR}/npl/ui/native/ui_text_cache.c
      ${CMAKE_CURRENT_SOURCE_DIR}/npl/ui/native/ui_path.c
      ${CMAKE_CURRENT_SOURCE_DIR}/npl/ui/native/ui_ffi.c
    )
    set(_npl_ui_libs "")
    set(_npl_ui_defs "")
    set(_npl_ui_includes "${CMAKE_SOURCE_DIR}/runtime" "${NPL_WGPU_NATIVE_DIR}/include")
    set(_npl_ui_meta_libs "")

    if(WIN32)
      list(APPEND _npl_ui_sources ${CMAKE_CURRENT_SOURCE_DIR}/npl/ui/native/ui_platform_win32.c)
      if(EXISTS "${NPL_WGPU_NATIVE_DIR}/lib/libwgpu_native.dll.a")
        set(_npl_wgpu_link "${NPL_WGPU_NATIVE_DIR}/lib/libwgpu_native.dll.a")
      else()
        set(_npl_wgpu_link "${NPL_WGPU_NATIVE_DIR}/lib/wgpu_native.dll.lib")
      endif()
      set(_npl_wgpu_runtime "${NPL_WGPU_NATIVE_DIR}/lib/wgpu_native.dll")
      list(APPEND _npl_ui_libs "${_npl_wgpu_link}" user32 gdi32 imm32)
      list(APPEND _npl_ui_meta_libs wgpu_native user32 gdi32 imm32)
    elseif(APPLE)
      enable_language(OBJC)
      list(APPEND _npl_ui_sources ${CMAKE_CURRENT_SOURCE_DIR}/npl/ui/native/ui_platform_macos.m)
      set(_npl_wgpu_link "${NPL_WGPU_NATIVE_DIR}/lib/libwgpu_native.dylib")
      set(_npl_wgpu_runtime "${NPL_WGPU_NATIVE_DIR}/lib/libwgpu_native.dylib")
      list(APPEND _npl_ui_libs "${_npl_wgpu_link}"
        "-framework Cocoa" "-framework QuartzCore" "-framework CoreText"
        "-framework CoreGraphics" "-framework CoreFoundation")
      # nplc links the static archive without CMake, so native.meta must
      # carry the frameworks and the bundled wgpu library as linker flags.
      list(APPEND _npl_ui_meta_libs wgpu_native
        "-Wl,-framework,Cocoa" "-Wl,-framework,QuartzCore"
        "-Wl,-framework,CoreText" "-Wl,-framework,CoreGraphics"
        "-Wl,-framework,CoreFoundation")
    else()
      list(APPEND _npl_ui_sources ${CMAKE_CURRENT_SOURCE_DIR}/npl/ui/native/ui_platform_linux.c)
      set(_npl_wgpu_link "${NPL_WGPU_NATIVE_DIR}/lib/libwgpu_native.so")
      set(_npl_wgpu_runtime "${NPL_WGPU_NATIVE_DIR}/lib/libwgpu_native.so")
      find_package(PkgConfig QUIET)
      if(PkgConfig_FOUND)
        pkg_check_modules(NPL_UI_X11 QUIET x11)
        pkg_check_modules(NPL_UI_FT QUIET freetype2 fontconfig)
      endif()
      if(NPL_UI_X11_FOUND)
        list(APPEND _npl_ui_includes ${NPL_UI_X11_INCLUDE_DIRS})
        list(APPEND _npl_ui_libs ${NPL_UI_X11_LIBRARIES})
      else()
        list(APPEND _npl_ui_libs X11)
      endif()
      if(NPL_UI_FT_FOUND)
        list(APPEND _npl_ui_defs NPL_UI_HAS_FREETYPE=1)
        list(APPEND _npl_ui_includes ${NPL_UI_FT_INCLUDE_DIRS})
        list(APPEND _npl_ui_libs ${NPL_UI_FT_LIBRARIES})
      endif()
      list(APPEND _npl_ui_libs "${_npl_wgpu_link}" m pthread)
      list(APPEND _npl_ui_meta_libs wgpu_native X11)
      if(NPL_UI_FT_FOUND)
        list(APPEND _npl_ui_meta_libs freetype fontconfig)
      endif()
    endif()

    # WGSL sources stay as standalone files; the build embeds them so the
    # installed library has no loose shader files at runtime.
    set(_npl_ui_shader_dir ${CMAKE_CURRENT_SOURCE_DIR}/npl/ui/native/shaders)
    set(_npl_ui_shader_header ${CMAKE_BINARY_DIR}/generated/ui_shaders_embedded.h)
    file(GLOB _npl_ui_shader_files CONFIGURE_DEPENDS
      ${_npl_ui_shader_dir}/*.wgsl)
    add_custom_command(
      OUTPUT ${_npl_ui_shader_header}
      COMMAND ${CMAKE_COMMAND} -E make_directory ${CMAKE_BINARY_DIR}/generated
      COMMAND ${CMAKE_COMMAND}
              -DSHADER_DIR=${_npl_ui_shader_dir}
              -DOUT=${_npl_ui_shader_header}
              -P ${CMAKE_SOURCE_DIR}/cmake/embed_shaders.cmake
      DEPENDS ${_npl_ui_shader_files} ${CMAKE_SOURCE_DIR}/cmake/embed_shaders.cmake
      COMMENT "Embedding WGSL shaders"
      VERBATIM)
    add_custom_target(npl_ui_shaders DEPENDS ${_npl_ui_shader_header})

    add_library(npl_ui_objects OBJECT ${_npl_ui_sources})
    add_dependencies(npl_ui_objects npl_ui_shaders)
    target_include_directories(npl_ui_objects PRIVATE ${_npl_ui_includes}
      ${CMAKE_BINARY_DIR}/generated)
    if(_npl_ui_defs)
      target_compile_definitions(npl_ui_objects PRIVATE ${_npl_ui_defs})
    endif()
    set_target_properties(npl_ui_objects PROPERTIES POSITION_INDEPENDENT_CODE ON)

    add_library(npl_ui_static STATIC $<TARGET_OBJECTS:npl_ui_objects>)
    target_link_libraries(npl_ui_static PUBLIC ${_npl_ui_libs})
    set_target_properties(npl_ui_static PROPERTIES
      PREFIX "lib"
      OUTPUT_NAME npl_ui
      ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})

    add_library(npl_ui SHARED $<TARGET_OBJECTS:npl_ui_objects>)
    target_link_libraries(npl_ui PRIVATE npl_runtime_shared ${_npl_ui_libs})
    set_target_properties(npl_ui PROPERTIES
      PREFIX "lib"
      OUTPUT_NAME npl_ui
      LIBRARY_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
      RUNTIME_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR}
      ARCHIVE_OUTPUT_DIRECTORY ${NPL_NATIVE_DIR})
    if(WIN32)
      target_link_options(npl_ui PRIVATE -Wl,--export-all-symbols)
    elseif(APPLE)
      set_target_properties(npl_ui PROPERTIES
        BUILD_RPATH "${CMAKE_BINARY_DIR}/runtime;${NPL_NATIVE_DIR}"
        INSTALL_RPATH "@loader_path;@loader_path/..")
    else()
      set_target_properties(npl_ui PROPERTIES
        BUILD_RPATH "${CMAKE_BINARY_DIR}/runtime;${NPL_NATIVE_DIR}"
        INSTALL_RPATH "$ORIGIN;$ORIGIN/..")
    endif()

    if(EXISTS "${_npl_wgpu_runtime}")
      add_custom_command(TARGET npl_ui POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E copy_if_different
          "${_npl_wgpu_runtime}" "${NPL_NATIVE_DIR}"
        COMMENT "Copying wgpu-native runtime library to ${NPL_NATIVE_DIR}")
      if(WIN32)
        add_custom_command(TARGET npl_ui POST_BUILD
          COMMAND ${CMAKE_COMMAND} -E copy_if_different
            "${_npl_wgpu_runtime}" "${CMAKE_BINARY_DIR}/bin"
          COMMAND ${CMAKE_COMMAND} -E copy_if_different
            "${_npl_wgpu_link}" "${NPL_NATIVE_DIR}"
          COMMENT "Copying wgpu_native.dll and import library")
      endif()
    endif()
    add_custom_command(TARGET npl_ui POST_BUILD
      COMMAND ${CMAKE_COMMAND} -E make_directory "${CMAKE_BINARY_DIR}/share/npl/lib/npl/ui"
      COMMAND ${CMAKE_COMMAND} -E copy_if_different
        "${CMAKE_CURRENT_SOURCE_DIR}/npl/ui.sld"
        "${CMAKE_BINARY_DIR}/share/npl/lib/npl/ui.sld"
      COMMAND ${CMAKE_COMMAND} -E copy_directory
        "${CMAKE_CURRENT_SOURCE_DIR}/npl/ui"
        "${CMAKE_BINARY_DIR}/share/npl/lib/npl/ui"
      COMMENT "Syncing (npl ui) Scheme libraries into build share/npl/lib")

    install(TARGETS npl_ui npl_ui_static
      RUNTIME DESTINATION bin
      ARCHIVE DESTINATION lib/npl/native
      LIBRARY DESTINATION lib/npl/native)
    # nplc's default static link mode needs the archive; keep both artifacts
    # produced by a single `npl_ui` build.
    add_dependencies(npl_ui npl_ui_static)
    npl_native_meta(npl_ui external ${_npl_ui_meta_libs})
    message(STATUS "NPL UI native package enabled (wgpu-native: ${NPL_WGPU_NATIVE_DIR})")
  else()
    message(STATUS "NPL UI native package skipped (run tools/fetch_wgpu_native.* to enable)")
  endif()
endif()

file(APPEND ${NPL_NATIVE_DIR}/native.meta ")\n")

# nplc reads these beside libnpl_runtime.a.
if(WIN32)
  file(WRITE ${NPL_NATIVE_DIR}/core.meta
    "(core-native \"npl_time\")\n(core-native \"npl_net\")\n(core-native \"npl_fs\")\n")
  install(TARGETS npl_time npl_time_shared npl_net npl_net_shared npl_fs npl_fs_shared
          npl_demo_crc32 npl_demo_crc32_static
    RUNTIME DESTINATION bin
    ARCHIVE DESTINATION lib/npl/native
    LIBRARY DESTINATION lib/npl/native)
else()
  file(WRITE ${NPL_NATIVE_DIR}/core.meta
    "(core-native \"npl_time\")\n(core-native \"npl_unix\")\n(core-native \"npl_net\")\n(core-native \"npl_fs\")\n")
  install(TARGETS npl_time npl_time_shared npl_unix npl_unix_shared
          npl_net npl_net_shared npl_fs npl_fs_shared
          npl_demo_crc32 npl_demo_crc32_static
    ARCHIVE DESTINATION lib/npl/native
    LIBRARY DESTINATION lib/npl/native)
endif()
install(FILES ${NPL_NATIVE_DIR}/core.meta ${NPL_NATIVE_DIR}/native.meta
  DESTINATION lib/npl/native)
