cmake_minimum_required(VERSION 3.28)
project(obs-track-filter VERSION 0.8.3 LANGUAGES C CXX)

if(NOT WIN32 AND NOT UNIX AND NOT APPLE)
  message(FATAL_ERROR "Unsupported operating system")
endif()

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

option(TRACK_ENABLE_DOCK "Build the native Qt people dock" ON)
option(TRACK_BUILD_PLUGIN "Build OBS filter module (requires libobs SDK)" ON)
if(TRACK_BUILD_PLUGIN)
if(APPLE)
  foreach(path TRACK_OBS_LIBRARY TRACK_MEDIAPIPE_BRIDGE_LIBRARY TRACK_OPENCV_LIBRARY TRACK_POSE_MODEL)
    if(NOT EXISTS "${${path}}")
      message(FATAL_ERROR "Missing ${path}. Run ./scripts/macos/Setup.command and ./scripts/macos/Build.command.")
    endif()
  endforeach()
  if(NOT EXISTS "${TRACK_OBS_INCLUDE}/obs-module.h")
    message(FATAL_ERROR "Missing OBS headers. Run ./scripts/macos/Setup.command.")
  endif()
  add_library(OBS::libobs SHARED IMPORTED)
  set_target_properties(OBS::libobs PROPERTIES
    IMPORTED_LOCATION "${TRACK_OBS_LIBRARY}"
    INTERFACE_INCLUDE_DIRECTORIES "${TRACK_OBS_INCLUDE}")
else()
  find_package(libobs CONFIG REQUIRED)
endif()

add_library(obs-track-filter MODULE
  src/track-filter.cpp
  src/frame-capture.cpp
  src/mediapipe-loader.cpp
  src/person-tracker.cpp
  src/tracker-state.cpp
)

target_include_directories(obs-track-filter PRIVATE
  ${CMAKE_CURRENT_SOURCE_DIR}/include
  ${CMAKE_CURRENT_SOURCE_DIR}/src
)

target_link_libraries(obs-track-filter PRIVATE OBS::libobs ${CMAKE_DL_LIBS})
if(TRACK_ENABLE_DOCK)
  include(cmake/TrackingDock.cmake)
endif()

if(MSVC)
  target_compile_options(obs-track-filter PRIVATE /W4 /EHsc /utf-8 /permissive-)
  target_compile_definitions(obs-track-filter PRIVATE
    WIN32_LEAN_AND_MEAN
    NOMINMAX
    _CRT_SECURE_NO_WARNINGS
  )
else()
  target_compile_options(obs-track-filter PRIVATE -Wall -Wextra -Wpedantic)
endif()

set_target_properties(obs-track-filter PROPERTIES PREFIX "")

set(TRACK_MEDIAPIPE_BRIDGE_DLL "" CACHE FILEPATH
    "Path to the built Windows track_mediapipe.dll")
set(TRACK_OPENCV_RUNTIME_DLL "" CACHE FILEPATH
    "Path to opencv_world3410.dll required by the Windows MediaPipe bridge")
set(TRACK_POSE_MODEL "" CACHE FILEPATH
    "Path to pose_landmarker_lite.task")
set(TRACK_STAGE_DIR "${CMAKE_BINARY_DIR}/stage" CACHE PATH
    "Staging directory for an installable OBS plugin bundle")
set(TRACK_MEDIAPIPE_BRIDGE_LIBRARY "" CACHE FILEPATH
    "Linux/macOS libtrack_mediapipe.so or libtrack_mediapipe.dylib")

if(WIN32)
  if(CMAKE_VS_PLATFORM_NAME STREQUAL "ARM64" OR CMAKE_CXX_COMPILER_ARCHITECTURE_ID STREQUAL "ARM64" OR
      (NOT CMAKE_VS_PLATFORM_NAME AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(ARM64|arm64|aarch64)$"))
    include(cmake/WindowsArmBridge.cmake)
    set(windows_bridge "$<TARGET_FILE:track_mediapipe>")
    set(windows_runtime "${TRACK_MEDIAPIPE_C_DLL}")
    set(windows_runtime_name libmediapipe.dll)
  else()
    if(EXISTS "${TRACK_MEDIAPIPE_BRIDGE_DLL}")
      set(windows_bridge "${TRACK_MEDIAPIPE_BRIDGE_DLL}")
    endif()
    set(windows_runtime "${TRACK_OPENCV_RUNTIME_DLL}")
    set(windows_runtime_name opencv_world3410.dll)
  endif()
  set(TRACK_BUNDLE_ROOT "${TRACK_STAGE_DIR}/obs-track-filter")
  set(TRACK_BUNDLE_BIN "${TRACK_BUNDLE_ROOT}/bin/64bit")
  set(TRACK_BUNDLE_DATA "${TRACK_BUNDLE_ROOT}/data")

  function(track_install_windows_license source filename)
    set(path "${CMAKE_CURRENT_SOURCE_DIR}/${source}")
    add_custom_command(TARGET obs-track-filter POST_BUILD
      COMMAND ${CMAKE_COMMAND} -E make_directory "${TRACK_BUNDLE_DATA}/licenses"
      COMMAND ${CMAKE_COMMAND} -E copy_if_different "${path}" "${TRACK_BUNDLE_DATA}/licenses/${filename}"
      VERBATIM)
    install(FILES "${path}" DESTINATION "obs-track-filter/data/licenses" RENAME "${filename}")
  endfunction()
  track_install_windows_license(LICENSE Tracking-Person.txt)
  track_install_windows_license(README.md README.md)
  track_install_windows_license(bridge/mediapipe-c-0.10.35/LICENSE MediaPipe.txt)
  track_install_windows_license(licenses/SIMDe.txt SIMDe.txt)
  if(windows_runtime_name STREQUAL "opencv_world3410.dll")
    track_install_windows_license(licenses/OpenCV-3.4.10.txt OpenCV.txt)
    track_install_windows_license(licenses/zlib-OpenCV-3.4.10.txt zlib.txt)
  endif()

  add_custom_command(TARGET obs-track-filter POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E make_directory "${TRACK_BUNDLE_BIN}"
    COMMAND ${CMAKE_COMMAND} -E make_directory "${TRACK_BUNDLE_DATA}"
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
            "$<TARGET_FILE:obs-track-filter>"
            "${TRACK_BUNDLE_BIN}/obs-track-filter.dll"
    COMMAND ${CMAKE_COMMAND} -E copy_directory
            "${CMAKE_CURRENT_SOURCE_DIR}/data/effects" "${TRACK_BUNDLE_DATA}/effects"
    COMMAND ${CMAKE_COMMAND} -E copy_directory
            "${CMAKE_CURRENT_SOURCE_DIR}/data/locale" "${TRACK_BUNDLE_DATA}/locale"
    VERBATIM
  )

  if(windows_bridge)
    add_custom_command(TARGET obs-track-filter POST_BUILD
      COMMAND ${CMAKE_COMMAND} -E copy_if_different
              "${windows_bridge}"
              "${TRACK_BUNDLE_BIN}/track_mediapipe.dll"
      VERBATIM
    )
  else()
    message(WARNING
      "TRACK_MEDIAPIPE_BRIDGE_DLL is not set. The plugin DLL will build, "
      "but the staged bundle will not contain track_mediapipe.dll.")
  endif()

  if(EXISTS "${windows_runtime}")
    add_custom_command(TARGET obs-track-filter POST_BUILD
      COMMAND ${CMAKE_COMMAND} -E copy_if_different
              "${windows_runtime}"
              "${TRACK_BUNDLE_BIN}/${windows_runtime_name}"
      VERBATIM
    )
  else()
    message(WARNING
      "TRACK_OPENCV_RUNTIME_DLL is not set. MediaPipe may fail to load because "
      "the staged bundle will not contain opencv_world3410.dll.")
  endif()

  if(TRACK_POSE_MODEL AND EXISTS "${TRACK_POSE_MODEL}")
    add_custom_command(TARGET obs-track-filter POST_BUILD
      COMMAND ${CMAKE_COMMAND} -E make_directory
              "${TRACK_BUNDLE_DATA}/mediapipe"
      COMMAND ${CMAKE_COMMAND} -E copy_if_different
              "${TRACK_POSE_MODEL}"
              "${TRACK_BUNDLE_DATA}/mediapipe/pose_landmarker_lite.task"
      VERBATIM
    )
  else()
    message(WARNING
      "TRACK_POSE_MODEL is not set. The staged bundle will not contain "
      "pose_landmarker_lite.task.")
  endif()

  install(TARGETS obs-track-filter
    LIBRARY DESTINATION "obs-track-filter/bin/64bit"
    RUNTIME DESTINATION "obs-track-filter/bin/64bit")
  install(DIRECTORY data/effects data/locale
    DESTINATION "obs-track-filter/data")
  if(windows_bridge)
    install(FILES "${windows_bridge}"
      DESTINATION "obs-track-filter/bin/64bit"
      RENAME "track_mediapipe.dll")
  endif()
  if(EXISTS "${windows_runtime}")
    install(FILES "${windows_runtime}"
      DESTINATION "obs-track-filter/bin/64bit"
      RENAME "${windows_runtime_name}")
  endif()
  if(TRACK_POSE_MODEL AND EXISTS "${TRACK_POSE_MODEL}")
    install(FILES "${TRACK_POSE_MODEL}"
      DESTINATION "obs-track-filter/data/mediapipe"
      RENAME "pose_landmarker_lite.task")
  endif()
elseif(APPLE)
  target_link_options(obs-track-filter PRIVATE "LINKER:-headerpad_max_install_names")
  set_target_properties(obs-track-filter PROPERTIES
    PREFIX "" SUFFIX "" BUILD_WITH_INSTALL_RPATH YES
    INSTALL_RPATH "@executable_path/../Frameworks")
  set(contents "obs-track-filter.plugin/Contents")
  set(exec_perms OWNER_READ OWNER_WRITE OWNER_EXECUTE GROUP_READ GROUP_EXECUTE WORLD_READ WORLD_EXECUTE)
  math(EXPR TRACK_BUNDLE_VERSION "${PROJECT_VERSION_MAJOR} * 10000 + ${PROJECT_VERSION_MINOR} * 100 + ${PROJECT_VERSION_PATCH}")
  configure_file(cmake/Info.plist.in "${CMAKE_CURRENT_BINARY_DIR}/Info.plist" @ONLY)
  install(TARGETS obs-track-filter LIBRARY DESTINATION "${contents}/MacOS" PERMISSIONS ${exec_perms})
  install(FILES "${CMAKE_CURRENT_BINARY_DIR}/Info.plist" DESTINATION "${contents}")
  install(FILES "${TRACK_MEDIAPIPE_BRIDGE_LIBRARY}" DESTINATION "${contents}/Frameworks"
    PERMISSIONS ${exec_perms} RENAME libtrack_mediapipe.dylib)
  install(FILES "${TRACK_OPENCV_LIBRARY}" DESTINATION "${contents}/Frameworks"
    PERMISSIONS ${exec_perms} RENAME libopencv_world.410.dylib)
  install(FILES "${TRACK_POSE_MODEL}" DESTINATION "${contents}/Resources/mediapipe"
    RENAME pose_landmarker_lite.task)
  install(FILES data/effects/track_crop.effect DESTINATION "${contents}/Resources/effects")
  install(FILES data/locale/en-US.ini data/locale/ru-RU.ini DESTINATION "${contents}/Resources/locale")
else()
  include(GNUInstallDirs)
  option(TRACK_LINUX_PORTABLE "Stage a user-installed Linux plugin directory" ON)
  set(TRACK_PRIVATE_OPENCV_DIR "" CACHE PATH "Private OpenCV SONAME files and OpenCV-LICENSE")
  if(TRACK_LINUX_PORTABLE)
    set(track_linux_bin "obs-track-filter/bin/64bit")
    set(track_linux_data "obs-track-filter/data")
    foreach(input TRACK_MEDIAPIPE_BRIDGE_LIBRARY TRACK_POSE_MODEL)
      if(NOT EXISTS "${${input}}")
        message(FATAL_ERROR "Set ${input} to stage a complete Linux plugin")
      endif()
    endforeach()
    if(TRACK_PRIVATE_OPENCV_DIR)
      # Install real files under their SONAME, not symlinks back into a build prefix.
      file(GLOB track_cv_files CONFIGURE_DEPENDS "${TRACK_PRIVATE_OPENCV_DIR}/libopencv_*.so.*")
      if(NOT track_cv_files OR NOT EXISTS "${TRACK_PRIVATE_OPENCV_DIR}/OpenCV-LICENSE")
        message(FATAL_ERROR "TRACK_PRIVATE_OPENCV_DIR needs OpenCV SONAME files and OpenCV-LICENSE")
      endif()
      foreach(cv_file IN LISTS track_cv_files)
        if(IS_SYMLINK "${cv_file}")
          message(FATAL_ERROR "Expected a regular private OpenCV file: ${cv_file}")
        endif()
      endforeach()
      install(FILES ${track_cv_files} DESTINATION "${track_linux_bin}/obs-track-filter-runtime/opencv")
      install(FILES "${TRACK_PRIVATE_OPENCV_DIR}/OpenCV-LICENSE" DESTINATION "obs-track-filter/licenses")
    endif()
  else()
    set(track_linux_bin "${CMAKE_INSTALL_LIBDIR}/obs-plugins")
    set(track_linux_data "${CMAKE_INSTALL_DATADIR}/obs/obs-plugins/obs-track-filter")
  endif()
  set_target_properties(obs-track-filter PROPERTIES
    BUILD_RPATH "$ORIGIN"
    INSTALL_RPATH "$ORIGIN"
  )
  install(TARGETS obs-track-filter LIBRARY DESTINATION "${track_linux_bin}")
  install(DIRECTORY data/effects data/locale DESTINATION "${track_linux_data}")
  if(TRACK_POSE_MODEL AND EXISTS "${TRACK_POSE_MODEL}")
    install(FILES "${TRACK_POSE_MODEL}"
      DESTINATION "${track_linux_data}/mediapipe"
      RENAME pose_landmarker_lite.task)
  else()
    message(WARNING "Set TRACK_POSE_MODEL to the Pose Landmarker Lite .task bundle for tracking")
  endif()
  option(TRACK_LINUX_BRIDGE_BUILD_OUTPUT "The Linux build script supplies the MediaPipe bridge before compilation" OFF)
  if(TRACK_MEDIAPIPE_BRIDGE_LIBRARY AND (EXISTS "${TRACK_MEDIAPIPE_BRIDGE_LIBRARY}" OR TRACK_LINUX_BRIDGE_BUILD_OUTPUT))
    file(REAL_PATH "${TRACK_MEDIAPIPE_BRIDGE_LIBRARY}" linux_bridge)
    install(FILES "${linux_bridge}"
      DESTINATION "${track_linux_bin}/obs-track-filter-runtime"
      RENAME libtrack_mediapipe.so)
    set_property(TARGET obs-track-filter APPEND PROPERTY LINK_DEPENDS "${TRACK_MEDIAPIPE_BRIDGE_LIBRARY}")
    add_custom_command(TARGET obs-track-filter POST_BUILD
      COMMAND ${CMAKE_COMMAND} -E make_directory "$<TARGET_FILE_DIR:obs-track-filter>/obs-track-filter-runtime"
      COMMAND ${CMAKE_COMMAND} -E copy_if_different
        "${TRACK_MEDIAPIPE_BRIDGE_LIBRARY}"
        "$<TARGET_FILE_DIR:obs-track-filter>/obs-track-filter-runtime/libtrack_mediapipe.so"
      VERBATIM)
  else()
    message(WARNING "Set TRACK_MEDIAPIPE_BRIDGE_LIBRARY to the Linux Tasks bridge for tracking")
  endif()
endif()

endif()

option(TRACK_BUILD_TESTS "Build tracker and loader tests" ON)
if(TRACK_BUILD_TESTS)
  enable_testing()
  find_package(Threads REQUIRED)
  add_executable(dock-preview-test tests/dock-preview-test.cpp)
  target_include_directories(dock-preview-test PRIVATE src include)
  target_link_libraries(dock-preview-test PRIVATE Threads::Threads)
  add_test(NAME dock-preview-test COMMAND dock-preview-test)
  add_executable(dock-preview-bench tests/dock-preview-bench.cpp)
  target_include_directories(dock-preview-bench PRIVATE src include)
  target_link_libraries(dock-preview-bench PRIVATE Threads::Threads)
  if(WIN32 OR APPLE OR CMAKE_SYSTEM_NAME STREQUAL "Linux")
    add_executable(bridge-frame-check tests/bridge-frame-check.cpp src/mediapipe-loader.cpp)
    target_include_directories(bridge-frame-check PRIVATE include src)
    target_link_libraries(bridge-frame-check PRIVATE ${CMAKE_DL_LIBS} Threads::Threads)
    if(APPLE)
      target_link_libraries(bridge-frame-check PRIVATE "-framework CoreGraphics")
    endif()
  endif()

  add_executable(track-state-test
    tests/tracker-state-test.cpp
    src/tracker-state.cpp
  )
  target_include_directories(track-state-test PRIVATE include src)
  add_test(NAME track-state-test COMMAND track-state-test)

  add_executable(person-tracker-test
    tests/person-tracker-test.cpp
    src/person-tracker.cpp
  )
  target_include_directories(person-tracker-test PRIVATE include src)
  add_test(NAME person-tracker-test COMMAND person-tracker-test)

  add_library(track-mock-bridge MODULE tests/mock-mediapipe-bridge.cpp)
  target_include_directories(track-mock-bridge PRIVATE include)
  target_compile_definitions(track-mock-bridge PRIVATE TRACK_MP_BRIDGE_BUILD)
  set_target_properties(track-mock-bridge PROPERTIES PREFIX "")

  add_executable(mediapipe-loader-test
    tests/mediapipe-loader-test.cpp
    src/mediapipe-loader.cpp
  )
  target_include_directories(mediapipe-loader-test PRIVATE include src)
  target_link_libraries(mediapipe-loader-test PRIVATE ${CMAKE_DL_LIBS})
  add_test(NAME mediapipe-loader-test
    COMMAND mediapipe-loader-test $<TARGET_FILE:track-mock-bridge>)

  add_executable(frame-capture-policy-test tests/frame-capture-policy-test.cpp)
  target_include_directories(frame-capture-policy-test PRIVATE src)
  add_test(NAME frame-capture-policy-test COMMAND frame-capture-policy-test)

  add_executable(delegate-policy-test tests/delegate-policy-test.cpp)
  target_include_directories(delegate-policy-test PRIVATE include src)
  add_test(NAME delegate-policy-test COMMAND delegate-policy-test)

  foreach(test_target track-state-test person-tracker-test mediapipe-loader-test track-mock-bridge)
    if(MSVC)
      target_compile_options(${test_target} PRIVATE /W4 /EHsc /utf-8)
    else()
      target_compile_options(${test_target} PRIVATE -Wall -Wextra -Wpedantic)
    endif()
  endforeach()
  foreach(test_target track-state-test person-tracker-test mediapipe-loader-test
                      frame-capture-policy-test dock-preview-test delegate-policy-test)
    if(MSVC)
      target_compile_options(${test_target} PRIVATE /UNDEBUG)
    else()
      target_compile_options(${test_target} PRIVATE -UNDEBUG)
    endif()
  endforeach()
endif()