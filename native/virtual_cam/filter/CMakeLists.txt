cmake_minimum_required(VERSION 3.16)
project(koestream_vcam_filter LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

add_library(koestream_vcam_filter SHARED
    koestream_vcam_filter.cpp
    koestream_vcam_filter.def
)

target_compile_definitions(koestream_vcam_filter PRIVATE UNICODE _UNICODE NOMINMAX)

if(MSVC)
    target_compile_options(koestream_vcam_filter PRIVATE /W3 /EHsc)
endif()

target_link_libraries(koestream_vcam_filter PRIVATE
    strmiids
    ole32
    oleaut32
    advapi32
    winmm
    uuid
)
