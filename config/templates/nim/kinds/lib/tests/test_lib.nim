import std/unittest
import ../src/{{snake_name}}

suite "{{snake_name}}":
  test "version and greeting":
    check Version == "0.1.0"
    check greeting() == "hello from {{kebab_name}}"
