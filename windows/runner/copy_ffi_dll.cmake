if(EXISTS "${RELEASE_DLL}")
  execute_process(
    COMMAND "${CMAKE_COMMAND}" -E copy_if_different "${RELEASE_DLL}" "${DST_DIR}"
    RESULT_VARIABLE rc
  )
  if(NOT rc EQUAL 0)
    message(FATAL_ERROR "Failed to copy release koestream_ffi.dll to ${DST_DIR}")
  endif()
elseif(CONFIG STREQUAL "Debug" AND EXISTS "${DEBUG_DLL}")
  execute_process(
    COMMAND "${CMAKE_COMMAND}" -E copy_if_different "${DEBUG_DLL}" "${DST_DIR}"
    RESULT_VARIABLE rc
  )
  if(NOT rc EQUAL 0)
    message(FATAL_ERROR "Failed to copy debug koestream_ffi.dll to ${DST_DIR}")
  endif()
elseif(NOT CONFIG STREQUAL "Debug")
  message(FATAL_ERROR "Missing ${RELEASE_DLL} for ${CONFIG} build. Run: cargo build --release --manifest-path rust/Cargo.toml -p koestream-ffi")
endif()
