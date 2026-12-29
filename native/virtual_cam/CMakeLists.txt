cmake_minimum_required(VERSION 3.16)
project(koestream_vcam LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

add_library(koestream_vcam SHARED
    koestream_vcam.cpp
)

set_target_properties(koestream_vcam PROPERTIES
    PUBLIC_HEADER ""
    OUTPUT_NAME "koestream_vcam"
)
