#!/bin/sh

case ${0##*/} in
  run-make.sh) task=$1 ;;
  *) task=${0##*/} ;;
esac
readonly task

init="${XDG_CONFIG_HOME:-$HOME/.config}/husky/init.sh"
if [ -f "$init" ]; then
  . "$init" </dev/null
fi
[ "${HUSKY:-}" = 0 ] && exit 0
export PATH="node_modules/.bin:$PATH"

if ! command -v cargo-make >/dev/null 2>&1; then
  cargo install cargo-make --locked </dev/null || exit $?
fi

exec cargo make "$task"
