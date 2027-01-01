cmake_minimum_required(VERSION 3.10)
project(ubaa_bg_napi LANGUAGES CXX)

add_library(ubaa_bg_napi SHARED ubaa_bg_napi.cpp)
target_compile_features(ubaa_bg_napi PRIVATE cxx_std_17)
# 与 iOS 共用 Rust 的 C 接口声明，仅在运行时加载 Bridge。
target_include_directories(ubaa_bg_napi PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}/../../../../../../../packages/ubaa_bindings/ios/Classes")
target_link_libraries(ubaa_bg_napi PRIVATE libace_napi.z.so dl)
