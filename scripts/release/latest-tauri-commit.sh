#!/bin/bash

# Print the latest commit that modified Tauri-related files.

TAURI_PATTERNS=(
    "src-tauri/"
    "crates/"
    "Cargo.toml"
    "Cargo.lock"
    "tauri.conf.json"
    ":(glob)tauri.*.conf.json"
    "package.json"
    "pnpm-lock.yaml"
    "src/"
)

LATEST_COMMIT=$(git log --format="%H" -n 1 -- "${TAURI_PATTERNS[@]}")

if [[ -z "$LATEST_COMMIT" ]]; then
    echo "Error: No commits found for Tauri-related files" >&2
    exit 1
fi

echo "$LATEST_COMMIT"
