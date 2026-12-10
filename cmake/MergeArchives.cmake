# Merge multiple static archives into a single self-contained archive.
# Invoked as:
#   cmake -DOUT=<out.a> -DAR=<ar> -DAPPLE=<0|1> -DLIBS="<a.a>;<b.a>;..." -P MergeArchives.cmake

if(NOT OUT OR NOT LIBS)
  message(FATAL_ERROR "MergeArchives.cmake requires OUT and LIBS")
endif()

get_filename_component(_out_dir "${OUT}" DIRECTORY)
file(MAKE_DIRECTORY "${_out_dir}")
file(REMOVE "${OUT}")

if(APPLE)
  execute_process(
    COMMAND /usr/bin/libtool -static -o "${OUT}" ${LIBS}
    RESULT_VARIABLE _rc
  )
  if(NOT _rc EQUAL 0)
    message(FATAL_ERROR "libtool -static failed with exit code ${_rc}")
  endif()
else()
  set(_tmp_dir "${OUT}.merge_tmp")
  file(REMOVE_RECURSE "${_tmp_dir}")
  file(MAKE_DIRECTORY "${_tmp_dir}")

  set(_idx 0)
  set(_all_objs "")
  foreach(_lib IN LISTS LIBS)
    set(_sub "${_tmp_dir}/lib_${_idx}")
    file(MAKE_DIRECTORY "${_sub}")
    execute_process(
      COMMAND "${AR}" x "${_lib}"
      WORKING_DIRECTORY "${_sub}"
      RESULT_VARIABLE _rc
    )
    if(NOT _rc EQUAL 0)
      file(REMOVE_RECURSE "${_tmp_dir}")
      message(FATAL_ERROR "${AR} x ${_lib} failed with exit code ${_rc}")
    endif()
    file(GLOB _objs "${_sub}/*.o" "${_sub}/*.obj")
    list(APPEND _all_objs ${_objs})
    math(EXPR _idx "${_idx} + 1")
  endforeach()

  execute_process(
    COMMAND "${AR}" rcs "${OUT}" ${_all_objs}
    RESULT_VARIABLE _rc
  )
  file(REMOVE_RECURSE "${_tmp_dir}")
  if(NOT _rc EQUAL 0)
    message(FATAL_ERROR "${AR} rcs ${OUT} failed with exit code ${_rc}")
  endif()
endif()
