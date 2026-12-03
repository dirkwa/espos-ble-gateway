# SPDX-FileCopyrightText: 2026 Dirk Wahrheit
# SPDX-License-Identifier: Apache-2.0
#
# espos-ble-gateway: a pure ESP-IDF 6 project. WiFi, config, the web UI,
# SignalK discovery/token/stream, OTA and the BLE gateway itself all come from
# the espOS submodule (espos/); this project is the board wiring: which
# components are in the build (main/CMakeLists.txt), which partition table,
# and the few sdkconfig lines that differ from espOS's.
#
# Build:  . <IDF v6.1.1>/export.sh
#         espos/scripts/build.sh -B build-esp32p4 -DSDKCONFIG=build-esp32p4/sdkconfig -DIDF_TARGET=esp32p4 build
#         a board variant (boards/<name>.defaults): add -DGATEWAY_BOARD=<name>
cmake_minimum_required(VERSION 3.22)

# The IDF version pin, espOS's sdkconfig defaults, its components on
# EXTRA_COMPONENT_DIRS, the signing key and the re-sign-on-key-change
# workaround all live in espOS's prologue (espos/docs/development.md,
# "Building a firmware on espOS"). They used to be ~55 lines of CMake plus a
# mirrored sdkconfig.defaults in every project, which had already started to
# drift — and the signing half of it is exactly the code that must not, since
# getting it wrong yields a gateway that flashes fine over USB and then
# rejects every OTA.
#
# Own partition table rather than the bundled espos/partitions/16mb.csv: the
# slot offsets differ, and a device keeps the table it was flashed with — OTA
# replaces app slots, never the table — so switching would turn the next
# update into a USB reflash. partitions.csv explains its sizing. The ESP32-C5
# has its own table with larger app slots (partitions-esp32c5.csv says why).
include("${CMAKE_CURRENT_LIST_DIR}/espos/cmake/espos_project.cmake")
set(_partitions "${CMAKE_CURRENT_LIST_DIR}/partitions.csv")
if(IDF_TARGET STREQUAL "esp32c5")
    set(_partitions "${CMAKE_CURRENT_LIST_DIR}/partitions-esp32c5.csv")
endif()

# A board variant: boards/<name>.defaults, applied after sdkconfig.defaults
# (espOS's ESPOS_EXTRA_SDKCONFIG_DEFAULTS), and the table the board needs.
# Unset, the build is the per-chip image the releases carry.
set(GATEWAY_BOARD "" CACHE STRING "Board variant, a file boards/<name>.defaults (empty: the per-chip image)")
if(GATEWAY_BOARD)
    set(_board_defaults "${CMAKE_CURRENT_LIST_DIR}/boards/${GATEWAY_BOARD}.defaults")
    if(NOT EXISTS "${_board_defaults}")
        file(GLOB _boards RELATIVE "${CMAKE_CURRENT_LIST_DIR}/boards" "${CMAKE_CURRENT_LIST_DIR}/boards/*.defaults")
        string(REPLACE ".defaults" "" _boards "${_boards}")
        message(FATAL_ERROR "GATEWAY_BOARD=${GATEWAY_BOARD}: there is no boards/${GATEWAY_BOARD}.defaults (boards: ${_boards})")
    endif()
    list(APPEND ESPOS_EXTRA_SDKCONFIG_DEFAULTS "${_board_defaults}")
endif()
# The Aptinex IsolPoE is a classic ESP32 with 4 MB. espOS's 4 MB table has two
# 1.7 MB OTA slots, room for the 1.3 MB ESP32 image, where partitions-4mb.csv
# gives up OTA for the 2.1 MB C6 image. A bundled table also sets the flash
# size, over the 16 MB in sdkconfig.defaults.
if(GATEWAY_BOARD STREQUAL "aptinex-isolpoe")
    set(_partitions "${ESPOS_PARTITIONS_DIR}/4mb.csv")
endif()
espos_project_prologue(NAME "ble-gateway" PARTITIONS "${_partitions}"
                       COMPONENTS espos_ble espos_eth)

project(ble_gateway)

# The ESP32-C5 runs this firmware only on espOS 0.18.0 or newer: PSRAM in use
# (sdkconfig.defaults.esp32c5) needs espOS's TLS pre-flight to measure PSRAM,
# and a shared radio needs the gateway to stop scanning while the station
# associates (signalk-espOS/espOS#207). Built against an older espos submodule,
# the image would still boot -- and refuse every TLS handshake and take minutes
# to join WiFi. Refusing the build is what keeps such an image out of a release.
idf_build_get_property(_target IDF_TARGET)
file(STRINGS "${CMAKE_CURRENT_LIST_DIR}/espos/version.txt" _espos_version LIMIT_COUNT 1)
if(_target STREQUAL "esp32c5" AND _espos_version VERSION_LESS "0.18.0")
    message(FATAL_ERROR "ble-gateway on esp32c5 needs espOS >= 0.18.0; the espos submodule is at ${_espos_version}")
endif()

# The Aptinex's PHY oscillator is switched by a GPIO, which espOS drives from
# 0.35.0 on. An older espOS ignores CONFIG_ESPOS_ETH_PHY_POWER_GPIO with a
# warning, and the image boots with no Ethernet link and no other network.
if(GATEWAY_BOARD STREQUAL "aptinex-isolpoe")
    if(NOT _target STREQUAL "esp32")
        message(FATAL_ERROR "GATEWAY_BOARD=aptinex-isolpoe is an ESP32 board; build it with -DIDF_TARGET=esp32")
    endif()
    if(_espos_version VERSION_LESS "0.35.0")
        message(FATAL_ERROR "GATEWAY_BOARD=aptinex-isolpoe needs espOS >= 0.35.0; the espos submodule is at ${_espos_version}")
    endif()
endif()

# The committed espOS web UI (espos/ui/dist-gz) → LittleFS "storage" image,
# flashed with `idf.py flash`. No Node step anywhere.
espos_project_ui_partition(NAME "ble-gateway")
