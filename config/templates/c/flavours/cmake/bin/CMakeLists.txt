# The build system. What this project is made of lives here; how you drive it lives in .make.lua.
cmake_minimum_required(VERSION 3.20)
project({{kebab_name}} VERSION 0.1.0 LANGUAGES C)

set(CMAKE_C_STANDARD 17)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)

add_library({{snake_name}}_lib src/{{snake_name}}.c)
target_include_directories({{snake_name}}_lib PUBLIC include)
target_compile_options({{snake_name}}_lib PRIVATE -Wall -Wextra -Wpedantic)

add_executable({{kebab_name}} src/main.c)
target_link_libraries({{kebab_name}} PRIVATE {{snake_name}}_lib)

option({{NAME}}_ENABLE_TESTS "Build the tests" ON)
if({{NAME}}_ENABLE_TESTS)
  enable_testing()
  add_executable(basic_test test/basic_test.c)
  target_link_libraries(basic_test PRIVATE {{snake_name}}_lib)
  add_test(NAME basic_test COMMAND basic_test)
endif()
