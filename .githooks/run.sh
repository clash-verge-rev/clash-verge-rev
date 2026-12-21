#!/bin/sh

task=${0##*/}
readonly task

export PATH="node_modules/.bin:$PATH"

if ! command -v cargo-make >/dev/null 2>&1; then
  cargo install cargo-make --locked </dev/null || exit $?
fi

exec cargo make "$task"
