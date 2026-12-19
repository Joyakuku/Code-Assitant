cmake_minimum_required(VERSION 3.5)
project(bridge_cloud)
set(CMAKE_CXX_STANDARD 17)
add_library(bridge_cloud SHARED bridge_cloud.cpp)
target_link_libraries(bridge_cloud PUBLIC libace_napi.z.so libasset_ndk.z.so)

set_target_properties(bridge_cloud PROPERTIES
    SKIP_BUILD_RPATH TRUE
    LINK_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/exports.map"
    LINK_FLAGS "-Wl,--version-script=${CMAKE_CURRENT_SOURCE_DIR}/exports.map -Wl,--gc-sections"
    LINK_FLAGS_RELEASE "-Wl,-s")
find_library(RCP_LIB NAMES rcp_c PATHS "${HMOS_SDK_NATIVE}/sysroot/usr/lib/aarch64-linux-ohos" NO_CMAKE_FIND_ROOT_PATH REQUIRED)
target_link_libraries(bridge_cloud PUBLIC ${RCP_LIB} libnative_vsync.so libnative_window.so libnative_media_codecbase.so libnative_media_core.so libnative_media_vdec.so)
