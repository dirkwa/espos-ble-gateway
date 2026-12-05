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
# (espOS's ESPOS_EXTRA_SDKCONFIG_DEFAULTS). Unset, the build is the per-chip
# image. -DGATEWAY_BOARD=<name> picks one. The release cannot set a CMake
# variable: espOS's shared build takes a board variant as defaults files (its
# sdkconfig_defaults input), so a boards/ file among
# ESPOS_EXTRA_SDKCONFIG_DEFAULTS picks its board the same way.
#
# The board file says everything particular to the board, this file's part
# included: CONFIG_GATEWAY_BOARD_TARGET (the chip), CONFIG_GATEWAY_BOARD_NAME
# (what the firmware reports) and CONFIG_GATEWAY_BOARD_PARTITIONS (the table,
# optional). Adding a board is adding a file. Nothing here names one.
set(GATEWAY_BOARD "" CACHE STRING "Board variant, a file boards/<name>.defaults (empty: the per-chip image)")
set(_board "${GATEWAY_BOARD}")
set(_board_in_extras FALSE)
foreach(_extra IN LISTS ESPOS_EXTRA_SDKCONFIG_DEFAULTS)
    # Resolved the way espOS resolves it.
    get_filename_component(_extra "${_extra}" ABSOLUTE BASE_DIR "${CMAKE_SOURCE_DIR}")
    get_filename_component(_extra_dir "${_extra}" DIRECTORY)
    get_filename_component(_extra_name "${_extra}" NAME)
    if(_extra_dir STREQUAL "${CMAKE_SOURCE_DIR}/boards" AND _extra_name MATCHES "^(.+)\\.defaults$")
        set(_extra_board "${CMAKE_MATCH_1}")
        if(NOT _board STREQUAL "" AND NOT _board STREQUAL _extra_board)
            message(FATAL_ERROR "two boards in one build: ${_board} and ${_extra_board}")
        endif()
        set(_board "${_extra_board}")
        set(_board_in_extras TRUE)
    endif()
endforeach()

# The value of CONFIG_<key> in the board file, quotes stripped; the last line
# wins, as it does for Kconfig.
function(_gateway_board_key file key out)
    file(STRINGS "${file}" _lines REGEX "^CONFIG_${key}=")
    set(_value "")
    foreach(_line IN LISTS _lines)
        string(REGEX REPLACE "^CONFIG_${key}=\"?([^\"]*)\"?$" "\\1" _value "${_line}")
    endforeach()
    set(${out} "${_value}" PARENT_SCOPE)
endfunction()

if(NOT _board STREQUAL "")
    set(_board_defaults "${CMAKE_SOURCE_DIR}/boards/${_board}.defaults")
    if(NOT EXISTS "${_board_defaults}")
        file(GLOB _boards RELATIVE "${CMAKE_SOURCE_DIR}/boards" "${CMAKE_SOURCE_DIR}/boards/*.defaults")
        string(REPLACE ".defaults" "" _boards "${_boards}")
        message(FATAL_ERROR "GATEWAY_BOARD=${_board}: there is no boards/${_board}.defaults (boards: ${_boards})")
    endif()
    if(NOT _board_in_extras)
        list(APPEND ESPOS_EXTRA_SDKCONFIG_DEFAULTS "${_board_defaults}")
    endif()
    _gateway_board_key("${_board_defaults}" GATEWAY_BOARD_NAME _board_name)
    _gateway_board_key("${_board_defaults}" GATEWAY_BOARD_TARGET _board_target)
    _gateway_board_key("${_board_defaults}" GATEWAY_BOARD_PARTITIONS _board_partitions)
    # Without a name the image looks like the per-chip one for the same chip,
    # and the Signal K manager cannot tell which of the two a device needs.
    if(_board_name STREQUAL "")
        message(FATAL_ERROR "boards/${_board}.defaults sets no CONFIG_GATEWAY_BOARD_NAME")
    endif()
    if(_board_target STREQUAL "")
        message(FATAL_ERROR "boards/${_board}.defaults sets no CONFIG_GATEWAY_BOARD_TARGET")
    endif()
    # espOS's table for a flash size also sets the flash size, over the 16 MB
    # in sdkconfig.defaults. espOS checks that the file exists.
    if(_board_partitions MATCHES "^[0-9]+mb$")
        set(_partitions "${ESPOS_PARTITIONS_DIR}/${_board_partitions}.csv")
    elseif(NOT _board_partitions STREQUAL "")
        set(_partitions "${CMAKE_SOURCE_DIR}/${_board_partitions}")
    endif()
    message(STATUS "ble-gateway: board ${_board} (${_board_name}, ${_board_target})")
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

if(NOT _board STREQUAL "")
    if(NOT _target STREQUAL _board_target)
        message(FATAL_ERROR "GATEWAY_BOARD=${_board} is an ${_board_target} board; build it with -DIDF_TARGET=${_board_target}")
    endif()
    # Every setting in the board file must be in the configuration as the file
    # says, the check espOS's release build makes (build-firmware.yml, "check
    # the board variant took effect"), here for every build. Otherwise an
    # image builds and boots without part of what makes it fit the board: an
    # espOS too old for an option ignores it with a warning (the Aptinex's PHY
    # power GPIO needs 0.35.0, and without it there is no Ethernet link), an
    # option whose dependency is off is dropped, and defaults reach only a
    # fresh sdkconfig, so one from an earlier build keeps its old values.
    idf_build_get_property(_sdkconfig SDKCONFIG)
    # Only option lines: a comment with an unbalanced "[" would merge list
    # elements and hide a match.
    file(STRINGS "${_sdkconfig}" _built REGEX "^(CONFIG_[A-Za-z0-9_]+=|# CONFIG_[A-Za-z0-9_]+ is not set$)")
    file(STRINGS "${_board_defaults}" _board_lines REGEX "^(CONFIG_[A-Za-z0-9_]+=.*|# CONFIG_[A-Za-z0-9_]+ is not set)$")
    set(_board_keys)
    # One MATCHES per branch: a failed match clears CMAKE_MATCH_<n>, so
    # "A MATCHES x OR A MATCHES y" loses the key the first one captured.
    foreach(_line IN LISTS _board_lines)
        set(_key "")
        if(_line MATCHES "^(CONFIG_[A-Za-z0-9_]+)=n$")
            set(_key "${CMAKE_MATCH_1}")
            set(_value "# ${_key} is not set")
        elseif(_line MATCHES "^# (CONFIG_[A-Za-z0-9_]+) is not set$")
            set(_key "${CMAKE_MATCH_1}")
            set(_value "# ${_key} is not set")
        elseif(_line MATCHES "^(CONFIG_[A-Za-z0-9_]+)=")
            set(_key "${CMAKE_MATCH_1}")
            set(_value "${_line}")
        endif()
        if(NOT _key STREQUAL "")
            set(_want_${_key} "${_value}")
            list(APPEND _board_keys ${_key})
        endif()
    endforeach()
    list(REMOVE_DUPLICATES _board_keys)
    foreach(_key IN LISTS _board_keys)
        list(FIND _built "${_want_${_key}}" _found)
        if(_found EQUAL -1)
            message(FATAL_ERROR "boards/${_board}.defaults sets '${_want_${_key}}', which is not in ${_sdkconfig}. "
                                "Either the espos submodule (${_espos_version}) is too old for the option, its dependency is off, "
                                "or that sdkconfig was made by an earlier build: delete it and build again.")
        endif()
    endforeach()
endif()

# The committed espOS web UI (espos/ui/dist-gz) → LittleFS "storage" image,
# flashed with `idf.py flash`. No Node step anywhere.
espos_project_ui_partition(NAME "ble-gateway")
