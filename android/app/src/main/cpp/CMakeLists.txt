cmake_minimum_required(VERSION 3.22.1)
project(mihomo_launcher)

add_library(mihomo_launcher SHARED mihomo_launcher.cpp)

find_library(log-lib log)
target_link_libraries(mihomo_launcher ${log-lib})

target_compile_features(mihomo_launcher PRIVATE cxx_std_17)
