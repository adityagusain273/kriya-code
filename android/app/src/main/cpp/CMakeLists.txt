cmake_minimum_required(VERSION 3.22.1)
project("kriya_integrity")

add_library(
    kriya_integrity
    SHARED
    native_integrity.cpp
)

find_library(log-lib log)

target_link_libraries(
    kriya_integrity
    ${log-lib}
)
