#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Dirk Wahrheit
# SPDX-License-Identifier: Apache-2.0
#
# Lists the board variants in boards/ as a JSON array for a workflow matrix:
#   [{"board":"aptinex-isolpoe","target":"esp32"}, ...]
# CI builds every one, and the release builds and attaches every one, so a
# new board needs a file and nothing in the workflows.
#
# Refuses a board the release could not name or build: the name goes into the
# asset names (ble-gateway-<name>-<version>-ota.bin), where it must not read
# as one of the per-chip images, and the target picks the chip it is built
# for. The build refuses the rest (CMakeLists.txt).
set -euo pipefail
cd "$(dirname "$0")/.."
shopt -s nullglob

entries=()
for f in boards/*.defaults; do
    name=$(basename "$f" .defaults)
    if [[ ! "$name" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]]; then
        echo "::error file=$f::a board name is lowercase letters and digits, joined by single hyphens: '$name' is not" >&2
        exit 1
    fi
    if [[ "$name" =~ ^esp32[a-z0-9]*$ ]]; then
        echo "::error file=$f::'$name' would read as a chip in the asset names: ble-gateway-$name-<version> is a per-chip image's name" >&2
        exit 1
    fi
    target=$(sed -n 's/^CONFIG_GATEWAY_BOARD_TARGET="\([^"]*\)"$/\1/p' "$f" | tail -n 1)
    if [[ ! "$target" =~ ^esp32[a-z0-9]*$ ]]; then
        echo "::error file=$f::CONFIG_GATEWAY_BOARD_TARGET must name the chip, e.g. \"esp32\" (found '${target}')" >&2
        exit 1
    fi
    board_name=$(sed -n 's/^CONFIG_GATEWAY_BOARD_NAME="\([^"]*\)"$/\1/p' "$f" | tail -n 1)
    if [ -z "$board_name" ]; then
        echo "::error file=$f::CONFIG_GATEWAY_BOARD_NAME is not set: without it the Signal K manager cannot tell this image from the $target one" >&2
        exit 1
    fi
    # Both values were checked against the patterns above, so they need no
    # escaping.
    entries+=("{\"board\":\"$name\",\"target\":\"$target\"}")
done

(IFS=,; echo "[${entries[*]}]")
