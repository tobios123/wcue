# wcue_local: the WCUE LED Box inside the app ("THIS DEVICE",
# firmware/wcue_box/src/local/local_box.h), built from the box's own code.
# Used by windows/CMakeLists.txt (wcue_local.dll next to the exe) and
# android/app/build.gradle.kts (libwcue_local.so in the APK).
cmake_minimum_required(VERSION 3.14)
project(wcue_local LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

get_filename_component(FW "${CMAKE_CURRENT_LIST_DIR}/../../firmware" ABSOLUTE)

# ArduinoJson (header only): PlatformIO's copy when there is one, else from GitHub
set(AJ_PIO "${FW}/wcue_box/.pio/libdeps/pc/ArduinoJson/src")
if(EXISTS "${AJ_PIO}/ArduinoJson.h")
  set(ARDUINOJSON_DIR "${AJ_PIO}")
else()
  include(FetchContent)
  FetchContent_Declare(ArduinoJson
    URL https://github.com/bblanchon/ArduinoJson/archive/refs/tags/v7.4.3.tar.gz)
  FetchContent_GetProperties(ArduinoJson)
  if(NOT arduinojson_POPULATED)
    FetchContent_Populate(ArduinoJson)
  endif()
  set(ARDUINOJSON_DIR "${arduinojson_SOURCE_DIR}/src")
endif()

file(GLOB PROTO_SRC "${FW}/wcue_box/lib/proto/*.cpp")
# the box's fixture library stays on the box: PERSONALITY uses the app's
list(FILTER PROTO_SRC EXCLUDE REGEX "/(fixlib|zfile)\\.cpp$")
file(GLOB ENGINE_SRC "${FW}/wcue_box/lib/show_engine/*.cpp")
list(FILTER ENGINE_SRC EXCLUDE REGEX "/dmx_input\\.cpp$")
file(GLOB FX_SRC "${FW}/common/lib/wcue_fx/*.cpp")

add_library(wcue_local SHARED
  "${FW}/wcue_box/src/local/local_box.cpp"
  ${PROTO_SRC} ${ENGINE_SRC} ${FX_SRC})
target_include_directories(wcue_local PRIVATE
  "${FW}/wcue_box/src/local"
  "${FW}/wcue_box/lib/proto"
  "${FW}/wcue_box/lib/show_engine"
  "${FW}/common/lib/wcue_fx"
  "${FW}/common/lib/wcue_audio"
  "${ARDUINOJSON_DIR}")
if(MSVC)
  target_compile_options(wcue_local PRIVATE /utf-8 /bigobj /W1 /FI"${CMAKE_CURRENT_LIST_DIR}/msvc_compat.h")
  target_compile_definitions(wcue_local PRIVATE _CRT_SECURE_NO_WARNINGS NOMINMAX _USE_MATH_DEFINES)
else()
  target_compile_options(wcue_local PRIVATE -O2 -fvisibility=hidden)
endif()
