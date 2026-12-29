# dled_local: the DLED Box inside the app ("THIS DEVICE",
# firmware/dled_box/src/local/local_box.h), built from the box's own code.
# Used by windows/CMakeLists.txt (wcue_local.dll next to the exe) and
# android/app/build.gradle.kts (libdled_local.so in the APK).
cmake_minimum_required(VERSION 3.14)
project(dled_local LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

get_filename_component(FW "${CMAKE_CURRENT_LIST_DIR}/../../firmware" ABSOLUTE)

# ArduinoJson (header only): PlatformIO's copy when there is one, else from GitHub
set(AJ_PIO "${FW}/dled_box/.pio/libdeps/pc/ArduinoJson/src")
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

file(GLOB PROTO_SRC "${FW}/dled_box/lib/proto/*.cpp")
# the box's fixture library stays on the box: PERSONALITY uses the app's
list(FILTER PROTO_SRC EXCLUDE REGEX "/(fixlib|zfile)\\.cpp$")
file(GLOB ENGINE_SRC "${FW}/dled_box/lib/show_engine/*.cpp")
list(FILTER ENGINE_SRC EXCLUDE REGEX "/dmx_input\\.cpp$")
file(GLOB FX_SRC "${FW}/common/lib/dled_fx/*.cpp")

add_library(dled_local SHARED
  "${FW}/dled_box/src/local/local_box.cpp"
  ${PROTO_SRC} ${ENGINE_SRC} ${FX_SRC})
target_include_directories(dled_local PRIVATE
  "${FW}/dled_box/src/local"
  "${FW}/dled_box/lib/proto"
  "${FW}/dled_box/lib/show_engine"
  "${FW}/common/lib/dled_fx"
  "${FW}/common/lib/dled_audio"
  "${ARDUINOJSON_DIR}")
if(MSVC)
  target_compile_options(dled_local PRIVATE /utf-8 /bigobj /W1 /FI"${CMAKE_CURRENT_LIST_DIR}/msvc_compat.h")
  target_compile_definitions(dled_local PRIVATE _CRT_SECURE_NO_WARNINGS NOMINMAX _USE_MATH_DEFINES)
else()
  target_compile_options(dled_local PRIVATE -O2 -fvisibility=hidden)
endif()
