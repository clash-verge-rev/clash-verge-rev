#!/bin/bash

case "$1" in
    upgrade|failed-upgrade|abort-upgrade|deconfigure)
        # Package upgrades must keep the installed service registered.
        ;;
    [1-9]*)
        # rpm %preun: $1 is the number of instances left; 1 or more means upgrade.
        ;;
    *)
        /usr/bin/clash-verge-service-uninstall
        ;;
esac

. /etc/os-release

if [ "$ID" = "deepin" ]; then
    if [ -f "/usr/share/applications/clash-verge.desktop" ]; then
        echo "Removing deepin desktop file"
        rm -vf "/usr/share/applications/clash-verge.desktop"
    fi
fi
