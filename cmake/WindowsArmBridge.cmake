set(TRACK_MEDIAPIPE_C_DLL "${PROJECT_SOURCE_DIR}/.deps/windows-arm64/libmediapipe.dll" CACHE FILEPATH "MediaPipe 0.10.35 Windows ARM64 C runtime")
if(NOT EXISTS "${TRACK_MEDIAPIPE_C_DLL}")
  message(FATAL_ERROR "Missing MediaPipe ARM64 runtime: ${TRACK_MEDIAPIPE_C_DLL}. Run scripts/windows/Setup.cmd -Architecture arm64.")
endif()
set(mp_definition "${PROJECT_SOURCE_DIR}/bridge/mediapipe-c.def")
set(mp_import "${CMAKE_CURRENT_BINARY_DIR}/mediapipe-import/$<CONFIG>/mediapipe-c-arm64.lib")
if(MSVC)
  add_custom_command(OUTPUT "${mp_import}"
    COMMAND ${CMAKE_COMMAND} -E make_directory "${CMAKE_CURRENT_BINARY_DIR}/mediapipe-import/$<CONFIG>"
    COMMAND "${CMAKE_AR}" /NOLOGO /MACHINE:ARM64 "/DEF:${mp_definition}" "/OUT:${mp_import}"
    DEPENDS "${mp_definition}" VERBATIM)
else()
  add_custom_command(OUTPUT "${mp_import}"
    COMMAND ${CMAKE_COMMAND} -E make_directory "${CMAKE_CURRENT_BINARY_DIR}/mediapipe-import/$<CONFIG>"
    COMMAND "${CMAKE_DLLTOOL}" -d "${mp_definition}" -l "${mp_import}"
    DEPENDS "${mp_definition}" VERBATIM)
endif()
add_custom_target(track_mediapipe_import DEPENDS "${mp_import}")
add_library(track_mediapipe SHARED bridge/track_mediapipe_tasks_bridge.cc)
add_dependencies(track_mediapipe track_mediapipe_import)
set_target_properties(track_mediapipe PROPERTIES PREFIX "")
target_compile_definitions(track_mediapipe PRIVATE TRACK_MP_BRIDGE_BUILD TRACK_MEDIAPIPE_C_API NOMINMAX WIN32_LEAN_AND_MEAN)
target_include_directories(track_mediapipe PRIVATE include bridge/mediapipe-c-0.10.35)
target_link_libraries(track_mediapipe PRIVATE "${mp_import}")
add_dependencies(obs-track-filter track_mediapipe)
set(mp_license "${PROJECT_SOURCE_DIR}/bridge/mediapipe-c-0.10.35/LICENSE")
add_custom_command(TARGET obs-track-filter POST_BUILD
  COMMAND ${CMAKE_COMMAND} -E make_directory "${TRACK_STAGE_DIR}/obs-track-filter/data/licenses"
  COMMAND ${CMAKE_COMMAND} -E copy_if_different "${mp_license}" "${TRACK_STAGE_DIR}/obs-track-filter/data/licenses/MediaPipe.txt"
  VERBATIM)
install(FILES "${mp_license}" DESTINATION "obs-track-filter/data/licenses" RENAME MediaPipe.txt)
