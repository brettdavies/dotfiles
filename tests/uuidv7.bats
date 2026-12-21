#!/usr/bin/env bats
# uuidv7 prints one RFC 9562 version 7 UUID: uuid.uuid7's on a Python that has it, built by hand on one that does not.
#
# Run: bats tests/uuidv7.bats
# run-tests: parallel

SCRIPT="$BATS_TEST_DIRNAME/../stow/local/dot-local/bin/uuidv7"
V7='^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'

# assert_v7_now: $output is one version 7 UUID whose timestamp is within 5 s of now.
assert_v7_now() {
  [[ $output =~ $V7 ]]
  local ms=$((16#${output:0:8}${output:9:4})) now
  now=$(($(date +%s) * 1000))
  ((ms > now - 5000 && ms < now + 5000))
}

@test "it runs through its own shebang and prints a version 7 UUID stamped now" {
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  assert_v7_now
}

@test "on a Python without uuid.uuid7 it builds a version 7 UUID stamped now" {
  run python3 -I -c 'import sys, uuid; uuid.__dict__.pop("uuid7", None); exec(open(sys.argv[1]).read())' "$SCRIPT"
  [ "$status" -eq 0 ]
  assert_v7_now
}

@test "two UUIDs differ" {
  [ "$("$SCRIPT")" != "$("$SCRIPT")" ]
}
