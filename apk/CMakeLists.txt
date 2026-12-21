cmake_minimum_required(VERSION 3.22.1)
project(aetheric LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/build/luau")
    set(LUAU_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/build/luau")
else()
    set(LUAU_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../ipa/third_party/luau")
endif()

add_library(luau_compiler OBJECT
    ${LUAU_ROOT}/Common/src/BytecodeWire.cpp
    ${LUAU_ROOT}/Common/src/StringUtils.cpp
    ${LUAU_ROOT}/Common/src/TimeTrace.cpp
    ${LUAU_ROOT}/Ast/src/Allocator.cpp
    ${LUAU_ROOT}/Ast/src/Ast.cpp
    ${LUAU_ROOT}/Ast/src/Confusables.cpp
    ${LUAU_ROOT}/Ast/src/Cst.cpp
    ${LUAU_ROOT}/Ast/src/Lexer.cpp
    ${LUAU_ROOT}/Ast/src/Location.cpp
    ${LUAU_ROOT}/Ast/src/Parser.cpp
    ${LUAU_ROOT}/Bytecode/src/BytecodeBuilder.cpp
    ${LUAU_ROOT}/Compiler/src/BuiltinFolding.cpp
    ${LUAU_ROOT}/Compiler/src/Builtins.cpp
    ${LUAU_ROOT}/Compiler/src/Compiler.cpp
    ${LUAU_ROOT}/Compiler/src/ConstantFolding.cpp
    ${LUAU_ROOT}/Compiler/src/CostModel.cpp
    ${LUAU_ROOT}/Compiler/src/TableShape.cpp
    ${LUAU_ROOT}/Compiler/src/Types.cpp
    ${LUAU_ROOT}/Compiler/src/ValueTracking.cpp
)

target_include_directories(luau_compiler PUBLIC
    ${LUAU_ROOT}/Common/include
    ${LUAU_ROOT}/Ast/include
    ${LUAU_ROOT}/Bytecode/include
    ${LUAU_ROOT}/Compiler/include
)

target_compile_options(luau_compiler PRIVATE -O2 -fvisibility=hidden -mbranch-protection=standard)

add_library(aetheric SHARED
    src/Main.cpp
    src/crash/CrashReporter.cpp
    src/fs/VirtualFS.cpp
    src/hooks/Hooks.cpp
    src/menu/Menu.cpp
    src/network/Networking.cpp
    src/runtime/bridge/ScriptBridge.cpp
    src/runtime/env/API.cpp
    src/runtime/env/Lib.cpp
    src/runtime/env/Roblox.cpp
    src/ui/MenuView.cpp
)

target_include_directories(aetheric PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src
    ${CMAKE_CURRENT_SOURCE_DIR}/../ipa/src
)

target_compile_options(aetheric PRIVATE
    -O2
    -fvisibility=hidden
    -mbranch-protection=standard
)

find_library(log-lib log)
find_library(android-lib android)

target_link_libraries(aetheric
    luau_compiler
    ${log-lib}
    ${android-lib}
)
