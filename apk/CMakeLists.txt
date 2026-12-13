cmake_minimum_required(VERSION 3.22.1)
project(aetheric LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

add_library(aetheric SHARED
    src/Main.cpp
)

target_include_directories(aetheric PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src
)

target_compile_options(aetheric PRIVATE
    -O2
    -fvisibility=hidden
)

find_library(log-lib log)
find_library(android-lib android)

target_link_libraries(aetheric
    ${log-lib}
    ${android-lib}
)
