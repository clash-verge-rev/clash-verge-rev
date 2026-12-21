#!/bin/bash
# Run in an isolated service registry. Never invoke macOS network tools.
set -eu
scripts=$(cd "$(dirname "$0")" && pwd)
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cd "$dir"
export service=wifi
function scutil() {
    local command
    read -r command
    case "$command" in
        *Global/IPv4*) echo "PrimaryService : $service" ;;
        *) echo "UserDefinedName : ${command##*/}" ;;
    esac
}
function networksetup() {
    local action=$1 port=$2
    shift 2
    case "$action" in
        -getdnsservers)
            if [ "$(cat "$port")" = empty ]; then
                echo "There aren't any DNS Servers set on $port."
            else
                cat "$port"
            fi
            ;;
        -setdnsservers)
            [ -z "${FAIL_WRITE:-}" ] || return 1
            printf '%s\n' "$@" >"$port"
            ;;
        *) return 1 ;;
    esac
}
default=$'114.114.114.114\n223.5.5.5\n1.1.1.1'
custom=$'114.114.114.114\n223.5.5.5'
function apply() { (set +eu; source "$scripts/set_dns.sh" "$1" "" "$default"); }
function restore() { (set +eu; source "$scripts/unset_dns.sh" "$default" ""); }

echo 192.0.2.1 >wifi
apply "$default"
apply "$custom"
[ "$(cat wifi)" = "$custom" ]
apply "$custom"
service=ethernet
echo 192.0.2.2 >ethernet
apply 198.18.0.2
restore
[ "$(cat wifi)" = 192.0.2.1 ]
[ "$(cat ethernet)" = 192.0.2.2 ]

# Resetting to the built-in list must not overwrite the pre-TUN automatic DNS setting.
echo empty >ethernet
apply "$custom"
apply "$default"
[ "$(cat ethernet)" = "$default" ]
restore
[ "$(cat ethernet)" = empty ]
[ ! -f .original_dns/ethernet ]

echo 192.0.2.2 >ethernet
apply "$custom"
if FAIL_WRITE=1 apply "$default"; then exit 1; fi
restore
[ "$(cat ethernet)" = 192.0.2.2 ]

apply "$custom"
echo 192.0.2.3 >ethernet
restore
[ "$(cat ethernet)" = 192.0.2.3 ]

# Interrupted switch after the write but before verification.
apply "$custom"
if FAIL_WRITE=1 apply "$default"; then exit 1; fi
echo "$default" >ethernet
restore
[ "$(cat ethernet)" = 192.0.2.3 ]

# A legacy backup can still own either historical list.
for previous in 114.114.114.114 "$default"; do
    echo "$previous" >ethernet
    echo 192.0.2.4 >.original_dns.txt
    apply "$custom"
    restore
    [ "$(cat ethernet)" = 192.0.2.4 ]
done
