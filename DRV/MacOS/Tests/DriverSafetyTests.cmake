# SPDX-License-Identifier: BSD-3-Clause

set(driver_source "${TIMECARD_SOURCE_DIR}/Driver/TimeCardDriver.cpp")
if(NOT EXISTS "${driver_source}")
    message(FATAL_ERROR "Driver source not found: ${driver_source}")
endif()
file(READ "${driver_source}" driver)

# These registers are synthesis-optional. They may only be read through a
# driver path that first proves the optional ToD telemetry span fits in BAR0.
string(FIND "${driver}" "TimeCardRegisterMapHasTODTelemetry(" tod_span_guard)
if(tod_span_guard EQUAL -1)
    message(FATAL_ERROR
        "Driver must guard optional ToD telemetry by BAR span")
endif()
foreach(optional_register IN ITEMS
        kTimeCardTodUtcStatus
        kTimeCardTodLeap
        kTimeCardTodGnssStatus
        kTimeCardTodSatellites)
    string(FIND "${driver}" "${optional_register}" optional_offset)
    if(optional_offset EQUAL -1)
        message(FATAL_ERROR
            "Driver must expose guarded optional register ${optional_register}")
    endif()
endforeach()

string(FIND "${driver}" "TimeCardBoardProfileForDevice" identity_check)
string(FIND "${driver}" "ConfigurationWrite16" first_config_write)
if(identity_check EQUAL -1 OR first_config_write EQUAL -1 OR
   identity_check GREATER first_config_write)
    message(FATAL_ERROR
        "PCI identity must be validated before configuration writes")
endif()

string(FIND "${driver}" "TimeCardWiWiRegisterMap(" wiwi_check)
if(wiwi_check EQUAL -1 OR wiwi_check GREATER first_config_write)
    message(FATAL_ERROR "Check WiWi PCI geometry before enabling memory access")
endif()
string(FIND "${driver}" "~kIOPCICommandBusLead" bus_lead_disabled)
if(bus_lead_disabled EQUAL -1)
    message(FATAL_ERROR
        "MMIO-only driver must explicitly leave PCI bus mastering disabled")
endif()

string(FIND "${driver}" "verifiedCommand" command_readback)
if(command_readback EQUAL -1)
    message(FATAL_ERROR
        "PCI command update must be read back before MMIO access")
endif()

string(REGEX MATCHALL "TimeCardPersistentClockControl\\(" control_preserves
    "${driver}")
list(LENGTH control_preserves control_preserve_count)
if(control_preserve_count LESS 2)
    message(FATAL_ERROR
        "GetTime and SetTime must preserve persistent clock-control bits")
endif()

string(FIND "${driver}"
    "const uint32_t configuredSource = TimeCardConfiguredClockSource(select)"
    restore_source)
if(restore_source EQUAL -1)
    message(FATAL_ERROR
        "SetTime must restore the configured low-byte clock source")
endif()

set(cli_source "${TIMECARD_SOURCE_DIR}/CLI/timecardctl.c")
file(READ "${cli_source}" cli)
string(FIND "${cli}" "set-card-from-system" explicit_set_command)
string(FIND "${cli}" "\"set-system\"" ambiguous_set_command)
if(explicit_set_command EQUAL -1 OR NOT ambiguous_set_command EQUAL -1)
    message(FATAL_ERROR
        "CLI must use the explicit set-card-from-system command name")
endif()

string(FIND "${cli}"
    "TimeCardConfiguredClockSource(info.clockSelect)" cli_low_byte_source)
if(cli_low_byte_source EQUAL -1)
    message(FATAL_ERROR
        "CLI must report the configured low-byte clock source")
endif()

foreach(required_cli_sma IN ITEMS
        "command_sma("
        "command_sma_set("
        "command_led("
        "command_led_set("
        "command_led_sma_auto("
        "command_led_gnss_auto("
        "command_led_auto("
        "command_i2c_status("
        "command_i2c_scan("
        "command_i2c_read("
        "command_i2c_mux("
        "command_sensors("
        "command_uart_observe("
        "command_uart_config("
        "command_uart_read("
        "command_uart_capture("
        "command_uart_write_hex("
        "command_ubx_poll_read("
        "build_ubx_poll("
        "gnss_fix_name("
        "icp10100_pressure_pascals("
        "print_sensor_capabilities("
        "print_imu_probe_detail("
        "UTC status:"
        "raw PHC; UTC/TAI epoch unqualified"
        "GNSS status:"
        "Satellites:"
        "SHTP header"
        "chip ID"
        "BNO08x"
        "\"sma\""
        "\"sma-set\""
        "\"led\""
        "\"led-set\""
        "\"led-sma-auto\""
        "\"led-gnss-auto\""
        "\"led-auto\""
        "\"i2c-status\""
        "\"i2c-scan\""
        "\"i2c-read\""
        "\"i2c-mux\""
        "\"sensors\""
        "\"uart-observe\""
        "\"uart-config\""
        "\"uart-read\""
        "\"uart-capture\""
        "\"uart-write-hex\""
        "\"ubx-poll-read\"")
    string(FIND "${cli}" "${required_cli_sma}" cli_sma_offset)
    if(cli_sma_offset EQUAL -1)
        message(FATAL_ERROR
            "CLI must expose SMA route and LED policy commands")
    endif()
endforeach()

set(control_center_source "${TIMECARD_SOURCE_DIR}/App/TimeCardClient.swift")
if(NOT EXISTS "${control_center_source}")
    message(FATAL_ERROR
        "Control Center IOKit client not found: ${control_center_source}")
endif()
file(READ "${control_center_source}" control_center)

foreach(required_selector IN ITEMS "selector: 0" "selector: 3")
    string(FIND "${control_center}" "${required_selector}" selector_offset)
    if(selector_offset EQUAL -1)
        message(FATAL_ERROR
            "Control Center must use read-only ${required_selector}")
    endif()
endforeach()

string(FIND "${control_center}" "setCardFromSystem" guarded_set_time)
string(FIND "${control_center}" "selector: 2" reviewed_set_selector)
if(guarded_set_time EQUAL -1 OR reviewed_set_selector EQUAL -1)
    message(FATAL_ERROR
        "Control Center must expose set-time only through a named guarded path")
endif()

foreach(required_control_center_sma IN ITEMS
        "querySMARoutes"
        "setSMARoute"
        "TimeCardSMARoute"
        "selector: 4"
        "selector: 5"
        "querySensors"
        "TimeCardSensorSnapshot"
        "queryI2CStatus"
        "probeI2C"
        "scanI2CBus"
        "readI2C"
        "queryI2CMux"
        "setI2CMux"
        "setLEDState"
        "queryLEDStates"
        "TimeCardI2CStatusSnapshot"
        "TimeCardI2CProbeResult"
        "TimeCardI2CTransferSnapshot"
        "TimeCardI2CMuxSnapshot"
        "TimeCardLEDState"
        "TimeCardSerialPort"
        "TimeCardSerialCapture"
        "listSerialPorts"
        "captureSerialPreview"
        "serialSpeed"
        "selector: 6"
        "selector: 7"
        "selector: 8"
        "selector: 9"
        "selector: 10"
        "selector: 11"
        "selector: 12"
        "todTelemetryAvailable"
        "gnssTelemetryAvailable"
        "gnssFixName"
        "selector: 13"
        "selector: 14"
        "selector: 15"
        "selector: 16"
        "selector: 17"
        "TimeCardUARTObservation"
        "TimeCardUARTReadResult"
        "TimeCardUARTWriteResult"
        "TimeCardUARTCapture"
        "captureUART"
        "captureSnapshot"
        "progress")
    string(FIND "${control_center}" "${required_control_center_sma}" control_sma_offset)
    if(control_sma_offset EQUAL -1)
        message(FATAL_ERROR
            "Control Center must expose SMA query and route controls")
    endif()
endforeach()

set(control_center_monitor_source "${TIMECARD_SOURCE_DIR}/App/TimeCardMonitor.swift")
if(NOT EXISTS "${control_center_monitor_source}")
    message(FATAL_ERROR
        "Control Center monitor not found: ${control_center_monitor_source}")
endif()
file(READ "${control_center_monitor_source}" control_center_monitor)
foreach(required_control_center_monitor IN ITEMS
        "applyGNSSLEDPolicy"
        "applySMALEDPolicy"
        "applyAllLEDPolicy"
        "TimeCardLEDPolicy.gnssPlans"
        "TimeCardLEDPolicy.smaPlan"
        "refreshAutomaticLEDs"
        "setAutomaticLEDEnabled"
        "automaticLEDState.reset()"
        "AutomaticLEDPolicyState.enabled(in: .standard)"
        "runReadOnlySelfTest"
        "TimeCardSelfTestReport"
        "buildSelfTestReport"
        "refreshSerialPorts"
        "serialCaptureInProgress"
        "uartCaptureInProgress"
        "startUARTCapture"
        "stopUARTCapture"
        "clearUARTCapture"
        "capture running"
        "TimeCardSessionLogEntry"
        "appendSessionLog"
        "clearSessionLog")
    string(FIND "${control_center_monitor}" "${required_control_center_monitor}" monitor_offset)
    if(monitor_offset EQUAL -1)
        message(FATAL_ERROR
            "Control Center monitor must expose LED policy and self-test controls")
    endif()
endforeach()

set(control_center_view_source "${TIMECARD_SOURCE_DIR}/App/ContentView.swift")
if(NOT EXISTS "${control_center_view_source}")
    message(FATAL_ERROR
        "Control Center SwiftUI view not found: ${control_center_view_source}")
endif()
file(READ "${control_center_view_source}" control_center_view)
file(READ "${TIMECARD_SOURCE_DIR}/App/ReceiverModels.swift" receiver_models)
string(APPEND control_center_view "\n${receiver_models}")
foreach(required_screenshot IN ITEMS
        "docs/screenshots/control-center-overview.png"
        "docs/screenshots/control-center-gnss-uart.png"
        "docs/screenshots/control-center-leds-sensors.png"
        "docs/screenshots/control-center-operations.png")
    if(NOT EXISTS "${TIMECARD_SOURCE_DIR}/${required_screenshot}")
        message(FATAL_ERROR
            "macOS Control Center screenshot is missing: ${required_screenshot}")
    endif()
endforeach()
foreach(required_control_center_view IN ITEMS
        "GNSSWorkspaceView"
        "I2CAndLEDView"
        "UTC and leap summary"
        "GNSS fix and satellite counts"
        "I2C controller registers"
        "I2C bus laboratory"
        "LED controller readback"
        "Production readiness self-test"
        "Run Self-Test"
        "Save Self-Test Report"
        "Configuration profile planner"
        "TimeCardConfigurationProfilePlan"
        "ConfigurationProfilePlannerView"
        "Copy Profile Plan"
        "GNSS disciplined"
        "External PPS"
        "PTP disciplined"
        "NMEA service"
        "Lab timing outputs"
        "configuration-profiles.txt"
        "advertised live subsystem"
        "Telemetry export"
        "Copy JSON"
        "Copy CSV"
        "Save JSON"
        "Save CSV"
        "telemetryJSONText"
        "telemetryCSVText"
        "UARTWorkspaceView"
        "macOS serial ports"
        "Refresh Ports"
        "NMEA decoder lab"
        "NMEASentence"
        "gllSummary"
        "vtgSummary"
        "gnsSummary"
        "gstSummary"
        "txtSummary"
        "hdtSummary"
        "thsSummary"
        "Checksum OK"
        "Checksum health"
        "Receiver stream summary"
        "ReceiverStreamSummaryView"
        "Decoded stream"
        "Receiver version"
        "Fix and position"
        "Receiver mixed stream decoder"
        "ReceiverMixedStreamView"
        "ReceiverStreamMessage"
        "rtcmMessageType"
        "RTCM3 corrections"
        "protocolSummary"
        "checksumSummary"
        "rtcmSummary"
        "rtcmMessageLabel"
        "GPS MSM"
        "GLONASS MSM"
        "Galileo MSM"
        "stationary RTK reference-station ARP"
        "RTCM3"
        "CRC24Q"
        "crc24q"
        "message type"
        "receiver-stream.txt"
        "Satellite signal table"
        "Satellite sky map"
        "ReceiverSatelliteSkyMapView"
        "North-up polar view"
        "ReceiverSatelliteSignal"
        "receiver-satellites.csv"
        "satelliteCSVText"
        "Serial preview capture"
        "Capture Preview"
        "Decode Capture"
        "u-blox UBX decoder lab"
        "Load Capture Bytes"
        "TimeCardUBXFrame"
        "parseFrames"
        "Session log and support bundle"
        "Save Support ZIP"
        "Time Card hardware UART"
        "Read Hardware"
        "Start Capture"
        "Save Capture"
        "uartCaptureInProgress"
        "startUARTCapture"
        "Live Time Card topology"
        "TimeCardTopologyDiagramView"
        "macOS service"
        "DriverKit"
        "PHC"
        "FPGA cores"
        "FPGA core readiness matrix"
        "FPGACoreReadinessMatrixView"
        "TimeCardFPGACoreReadiness"
        "PPS master/slave"
        "IRIG-B decoder"
        "DCF77 decoder"
        "NMEA generator"
        "SPI flash programmer"
        "fpga-core-readiness.txt"
        "Receiver validation checklist"
        "ReceiverValidationChecklistView"
        "ReceiverValidationChecklist"
        "MON-VER identity"
        "NAV-TIMELS UTC/leap"
        "TIM-TP time pulse"
        "RTCM3 correction health"
        "receiver-validation.txt"
        "Windows-style LED policy presets"
        "LEDPolicyPresetGrid"
        "LEDPolicyPresetCard"
        "GNSS health"
        "SMA direction"
        "Full front panel"
        "Apply All LED Policy"
        "Board variant compatibility"
        "BoardVariantCompatibilityView"
        "TimeCardBoardVariantCompatibility"
        "Meta/Facebook Time Card"
        "Celestica R4006"
        "WiWi Time Card (Rev 02)"
        "Orolia/Safran ART"
        "ADVA Time Card X1"
        "variant-compatibility.txt"
        "Send UBX Poll"
        "MON-VER"
        "MON-HW2"
        "NAV-DOP"
        "NAV-CLOCK"
        "NAV-TIMEGPS"
        "NAV-TIMEUTC"
        "NAV-TIMELS"
        "TIM-TP"
        "navDOPSummary"
        "navTimeUTCSummary"
        "navClockSummary"
        "monHWSummary"
        "pendingUBXAutoload"
        "hardware-uart.txt"
        "hardware-uart-capture.bin"
        "Copy Session Log"
        "Save Diagnostics"
        "Save Session Log"
        "Save Session JSON"
        "session-log.json"
        "saveOperationText"
        "supportBundleManifestText"
        "writeSupportData"
        "writeSupportBundle")
    string(FIND "${control_center_view}" "${required_control_center_view}" view_offset)
    if(view_offset EQUAL -1)
        message(FATAL_ERROR
            "Control Center must expose the GNSS summary workspace: ${required_control_center_view}")
    endif()
endforeach()

foreach(required_sensor_driver IN ITEMS
        "TimeCardBNO08xHeaderValid"
        "TimeCardBNO08xProbeLocked"
        "TimeCardBNO055ProbeLocked"
        "TimeCardSensorCapabilitiesForBoard"
        "TimeCardRegisterMapHasTODTelemetry"
        "kTimeCardTodGnssStatus"
        "kTimeCardInfoValidGNSSStatus")
    string(FIND "${driver}" "${required_sensor_driver}" sensor_driver_offset)
    if(sensor_driver_offset EQUAL -1)
        message(FATAL_ERROR
            "Driver must preserve the macOS sensor and IMU probe helpers")
    endif()
endforeach()

foreach(required_uart_driver IN ITEMS
        "TimeCardDriverHasUARTPort"
        "ObserveUART"
        "ConfigureUART"
        "ReadUART"
        "WriteUART"
        "UARTObserveAction"
        "UARTConfigureAction"
        "UARTReadAction"
        "UARTWriteAction")
    string(FIND "${driver}" "${required_uart_driver}" uart_driver_offset)
    if(uart_driver_offset EQUAL -1)
        message(FATAL_ERROR
            "Driver must expose guarded macOS UART stream access")
    endif()
endforeach()

set(abi_source "${TIMECARD_SOURCE_DIR}/Shared/TimeCardABI.h")
file(READ "${abi_source}" abi)
foreach(required_uart_abi IN ITEMS
        "TIMECARD_ABI_VERSION 12u"
        "kTimeCardCapabilityUART"
        "TimeCardUARTObserve"
        "TimeCardUARTConfig"
        "TimeCardUARTReadRequest"
        "TimeCardUARTTransfer"
        "kTimeCardMethodUARTObserve"
        "kTimeCardMethodUARTConfigure"
        "kTimeCardMethodUARTRead"
        "kTimeCardMethodUARTWrite")
    string(FIND "${abi}" "${required_uart_abi}" uart_abi_offset)
    if(uart_abi_offset EQUAL -1)
        message(FATAL_ERROR
            "Shared ABI must expose guarded macOS UART stream access")
    endif()
endforeach()

file(READ "${TIMECARD_SOURCE_DIR}/Shared/TimeCardTiming.h" timing_transactions)
foreach(required_motion_guard IN ITEMS
        "TimeCardMotionRequestValid(*request)"
        "ivars->registers.capabilities & kTimeCardCapabilityIMU"
        "ivars->registers.boardProfile != kTimeCardBoardFacebook"
        "ivars->registers.boardProfile != kTimeCardBoardCelestica"
        "ivars->registers.boardProfile != kTimeCardBoardWiWi"
        "TimeCardWiWiNeedsIdentity(selector)"
        "!ivars->driver->AllowsMethod(selector)"
        "0x50, 1, 0x43, id, sizeof(id)"
        "TimeCardIsR4006Identity(id)"
        "restored == savedMux"
        "sizeof(TimeCardIMURequest), 0, sizeof(TimeCardIMUTelemetry)")
    string(FIND "${driver}" "${required_motion_guard}" motion_guard_offset)
    if(motion_guard_offset EQUAL -1)
        message(FATAL_ERROR "Motion path lost guard: ${required_motion_guard}")
    endif()
endforeach()

foreach(required_timing_guard IN ITEMS
        "TimeCardTimingResult::stale"
        "TimeCardTimingResult::rollbackFailed"
        "request.expectedSource"
        "request.expectedControl"
        "TimeCardClockSourceMask"
        "TimeCardFrequencyOffset")
    string(FIND "${timing_transactions}" "${required_timing_guard}" timing_guard_offset)
    if(timing_guard_offset EQUAL -1)
        message(FATAL_ERROR "Timing transactions lost guard: ${required_timing_guard}")
    endif()
endforeach()

foreach(forbidden_operation IN ITEMS
        "IOConnectCallScalarMethod"
        "clock_settime"
        "settimeofday"
        "adjtime(")
    string(FIND "${control_center}" "${forbidden_operation}" operation_offset)
    if(NOT operation_offset EQUAL -1)
        message(FATAL_ERROR
            "Control Center contains forbidden write operation: "
            "${forbidden_operation}")
    endif()
endforeach()
