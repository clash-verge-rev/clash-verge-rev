#!/bin/sh

if ! command -v cargo-make >/dev/null 2>&1; then
  cargo install cargo-make --locked </dev/null || exit $?
fi

exec cargo make "$1"
