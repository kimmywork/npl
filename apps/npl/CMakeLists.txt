file(GLOB NPL_APP_SOURCES CONFIGURE_DEPENDS ${CMAKE_CURRENT_SOURCE_DIR}/*.scm)
set(NPL_APP_BIN ${NPL_BIN_DIR}/npl${CMAKE_EXECUTABLE_SUFFIX})
add_custom_command(
  OUTPUT ${NPL_APP_BIN}
  DEPENDS ${NPLC_BIN} npli ${NPL_APP_SOURCES} ${NPLI_SOURCES}
          npl_fs npl_time
  COMMAND ${NPLC_BIN} --cc ${CMAKE_C_COMPILER} --native=static
          ${CMAKE_CURRENT_SOURCE_DIR}/main.scm -o ${NPL_APP_BIN}
  COMMENT "npl: build project CLI"
  VERBATIM)
add_custom_target(npl ALL DEPENDS ${NPL_APP_BIN})
install(PROGRAMS ${NPL_APP_BIN} DESTINATION bin OPTIONAL)
