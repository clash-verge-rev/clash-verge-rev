#!/bin/bash
[ $# -lt 1 ] && echo "Usage: $0 <newline-separated DNS servers> [legacy state directory]" >&2 && exit 1

# Prints one value of a SystemConfiguration dictionary, or nothing when the key is absent.
function sc_value() {
    local dictionary
    dictionary=$(printf 'show %s\nquit\n' "$1" | scutil) || return 1
    sed -n "s/^ *$2 : //p" <<<"$dictionary"
}

# Prints the service's DNS servers, or "empty" when none is set; fails on any other answer.
function dns_of() {
    local dns line ip='^[0-9A-Fa-f]*[.:][0-9A-Fa-f.:]*(%[[:alnum:]_.-]+)?$'
    dns=$(networksetup -getdnsservers "$1") || return 1
    if [ "$dns" = "There aren't any DNS Servers set on $1." ]; then
        echo "empty"
        return
    fi
    [ -n "$dns" ] || return 1
    while read -r line; do
        [[ $line =~ $ip ]] || return 1
    done <<<"$dns"
    echo "$dns"
}

backup_header='# clash-verge-dns-managed'
legacy_dir=${2:-$PWD}
result=0

function matches_placeholder() {
    [ "$1" = "$3" ] || { [[ "$2" != "$backup_header"$'\n'* ]] && [ "$1" = "114.114.114.114" ]; }
}

# Older releases kept a single backup for whichever service was primary.
for dir in "$PWD" "$legacy_dir"; do
    [ -f "$dir/.original_dns.txt" ] || continue
    service_id=$(sc_value State:/Network/Global/IPv4 PrimaryService)
    if [ -z "$service_id" ] || ! hardware_port=$(sc_value "Setup:/Network/Service/$service_id" UserDefinedName) ||
        [ -z "$hardware_port" ] || ! current_dns=$(dns_of "$hardware_port") || ! original_dns=$(cat "$dir/.original_dns.txt"); then
        result=1
        continue
    fi
    if ! matches_placeholder "$current_dns" "$original_dns" "$1"; then
        rm -f "$dir/.original_dns.txt" || result=1
    elif ! mkdir -p "$dir/.original_dns"; then
        result=1
    elif [ -f "$dir/.original_dns/$service_id" ]; then
        rm -f "$dir/.original_dns.txt" || result=1
    elif ! mv "$dir/.original_dns.txt" "$dir/.original_dns/$service_id"; then
        result=1
    fi
done

function pending_backup_matches() {
    local slot saved
    for slot in .original_dns.txt "$legacy_dir/.original_dns.txt"; do
        [ -f "$slot" ] || continue
        saved=$(cat "$slot") || saved=
        matches_placeholder "$1" "$saved" "$2" && return 0
    done
    return 1
}

function restore_dns() {
    local dir=$1 placeholder=$2 backup service_id
    for backup in "$dir"/.original_dns/*; do
        [ -f "$backup" ] || continue
        service_id=${backup##*/}
        [ "$dir" != "$PWD" ] && [ -f ".original_dns/$service_id" ] && continue
        hardware_port=$(sc_value "Setup:/Network/Service/$service_id" UserDefinedName) || { result=1; continue; }
        # Kept for a service that is gone: there is nothing to write it back to.
        [ -n "$hardware_port" ] || continue
        if ! current_dns=$(dns_of "$hardware_port"); then
            echo "Cannot read DNS servers of $hardware_port." >&2
            result=1
            continue
        fi
        original_dns=$(cat "$backup") || { result=1; continue; }
        # A service no longer on its recorded placeholder was changed by someone else.
        if matches_placeholder "$current_dns" "$original_dns" "$placeholder"; then
            original_dns=${original_dns#"$backup_header"$'\n'}
            networksetup -setdnsservers "$hardware_port" $original_dns
            if [ "$(dns_of "$hardware_port")" != "$original_dns" ]; then
                echo "Failed to restore DNS for $hardware_port." >&2
                result=1
                continue
            fi
            current_dns=$original_dns
        fi
        pending_backup_matches "$current_dns" "$placeholder" && continue
        if [ "$dir" != "$legacy_dir" ] && [ -f "$legacy_dir/.original_dns/$service_id" ]; then
            rm -f "$legacy_dir/.original_dns/$service_id" || { result=1; continue; }
        fi
        rm -f "$backup" || result=1
    done
}

restore_dns "$PWD" "$1"
[ "$legacy_dir" = "$PWD" ] || restore_dns "$legacy_dir" "$1"
rmdir "$PWD/.original_dns" "$legacy_dir/.original_dns" 2>/dev/null
exit $result
