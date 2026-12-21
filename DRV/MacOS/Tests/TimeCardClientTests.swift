/* SPDX-License-Identifier: BSD-3-Clause */

import Foundation

@main
enum TimeCardClientTests {
    static func main() {
        precondition(
            TimeCardClient.localABILayoutIsValid,
            "Swift structures must preserve the DriverKit ABI v10 layout"
        )

        let utcStatus: UInt32 = (1 << 8) | (1 << 16) | 18
        let gnssStatus: UInt32 = (1 << 28) | (1 << 16) | (3 << 17)
        let satellites: UInt32 = (1 << 16) | (12 << 8) | 15
        let snapshot = TimeCardDeviceSnapshot(
            service: TimeCardServiceDescriptor(id: 0x1234),
            abiVersion: 9,
            driverVersion: 2,
            vendorID: 0x1d9b,
            deviceID: 0x0400,
            pciRevision: 0,
            boardProfile: 1,
            layout: 1,
            advertisedMSIXVectors: 0,
            barSize: 0x0200_0000,
            clockOffset: 0x0100_0000,
            todOffset: 0x0105_0000,
            capabilities: 0x10f,
            validFields: 0x1ff,
            clockVersion: 0x0102_0000,
            clockStatus: 1,
            clockSelect: 0xabcd_00fe,
            todVersion: 0x0102_0000,
            todStatus: 0,
            utcStatus: utcStatus,
            leap: 0,
            gnssStatus: gnssStatus,
            satellites: satellites,
            cardSeconds: 1_800_000_000,
            cardNanoseconds: 123_456_789,
            systemTimeBeforeNanoseconds: 10_000,
            systemTimeAfterNanoseconds: 10_900
        )

        let wiwi = TimeCardDeviceSnapshot(
            service: .init(id: 7), abiVersion: 12, driverVersion: 2,
            vendorID: 0x2163, deviceID: 0x1008, pciRevision: 2, boardProfile: 6,
            layout: 2, advertisedMSIXVectors: 64, barSize: 0x04000000,
            clockOffset: 0x03000000, todOffset: 0x03050000, capabilities: 0x1fff,
            validFields: 7, clockVersion: 0x01080000, clockStatus: 1, clockSelect: 1,
            todVersion: 0, todStatus: 0, utcStatus: 0, leap: 0, gnssStatus: 0,
            satellites: 0, cardSeconds: 10, cardNanoseconds: 5,
            systemTimeBeforeNanoseconds: 1, systemTimeAfterNanoseconds: 10)
        precondition(wiwi.boardName == "WiWi Time Card (Rev 02)" && wiwi.pciIdentity == "2163:1008")
        precondition(wiwi.supportsUARTWrite && wiwi.supportsFrequency && wiwi.supportsPPS)
        precondition(wiwi.capabilityNames.contains("Fused IMU") && !wiwi.gnssTelemetryAvailable)

        precondition(snapshot.boardName == "Meta/Facebook Time Card")
        precondition(snapshot.pciIdentity == "1d9b:0400")
        precondition(snapshot.layoutName == "Classic")
        precondition(snapshot.driverVersionText == "0.2")
        precondition(snapshot.sampleWindowNanoseconds == 900)
        precondition(snapshot.systemMidpointNanoseconds == 10_450)
        precondition(snapshot.clockInSync == true)
        precondition(snapshot.configuredClockSource == 0xfe)
        precondition(snapshot.todTelemetryAvailable)
        precondition(snapshot.gnssTelemetryAvailable)
        precondition(snapshot.utcOffsetSeconds == 18)
        precondition(snapshot.utcOffsetValid == true)
        precondition(snapshot.leapInformationValid == true)
        precondition(snapshot.gnssFixOK == true)
        precondition(snapshot.gnssFixValidityBitSet == true)
        precondition(snapshot.gnssFixCode == 3)
        precondition(snapshot.gnssFixName == "3-D fix")
        precondition(snapshot.seenSatellites == 15)
        precondition(snapshot.lockedSatellites == 12)
        precondition(snapshot.satelliteDataValid == true)
        precondition(snapshot.capabilityNames == [
            "Clock read", "Clock set", "Cross timestamp", "ToD",
            "UART",
        ])
        precondition(snapshot.supportsUART)
        precondition(snapshot.supportsUARTWrite)
        precondition(!snapshot.supportsClockSource && !snapshot.supportsFrequency)
        var clockControl = TimeCardClockControlState(source: 3, activeSource: 3,
                                                     supportedSources: 0xc000003f)
        precondition(clockControl.availableSources == [0, 1, 2, 3, 4, 5, 0xfe, 0xff])
        precondition(!clockControl.supports(6) && !clockControl.supports(7))
        precondition(!clockControl.supports(8) && !clockControl.supports(0xfd))
        precondition(!clockControl.supports(UInt32.max))
        clockControl.supportedSources |= 1 << 6
        precondition(clockControl.supports(6))
        precondition(TimeCardClockControlState.name(3) == "PPS")
        precondition(TimeCardClockControlState.name(0xfe) == "Registers")
        var counter = TimeCardFrequencyState(counter: 1, integrationSeconds: 1, flags: 7,
                                              frequencyHz: 10_000_000, control: 0x101)
        precondition(counter.measurementHz == 10_000_000 && counter.stateLabel == "Valid measurement")
        counter.flags = 31
        precondition(counter.measurementHz == nil && counter.stateLabel == "Measurement error")
        counter.flags = 23
        precondition(counter.measurementHz == nil && counter.stateLabel == "Counter overrun")
        counter.flags = 5
        precondition(counter.measurementHz == nil && counter.stateLabel == "Disabled")
        counter.flags = 3
        precondition(counter.measurementHz == nil && counter.stateLabel == "Waiting for measurement")
        counter.flags = 7; counter.integrationSeconds = 0
        precondition(counter.measurementHz == nil && counter.stateLabel == "Invalid integration interval")
        counter.flags = 0
        precondition(counter.measurementHz == nil && counter.stateLabel == "Unavailable")
        let timingJSON = try! JSONEncoder().encode(clockControl)
        precondition(try! JSONDecoder().decode(TimeCardClockControlState.self, from: timingJSON) == clockControl)

        let i2c = TimeCardI2CStatusSnapshot(
            flags: (1 << 0) | (1 << 1) | (1 << 3) | (1 << 4),
            offset: 0x0015_0000,
            control: 0x01,
            status: 0xc0,
            interruptStatus: 0xd0,
            interruptEnable: 0x28,
            txFifoOccupancy: 0,
            rxFifoOccupancy: 0,
            knownDeviceMask: 0x03
        )
        precondition(i2c.isPresent)
        precondition(i2c.isEnabled)
        precondition(!i2c.isBusBusy)
        precondition(i2c.isReceiveEmpty)
        precondition(i2c.isTransmitEmpty)
        precondition(i2c.knownDeviceNames == ["Mux", "LED"])

        let probe = TimeCardI2CProbeResult(
            address: 0x70,
            isPresent: true,
            controllerStatus: 0xc0,
            interruptStatus: 0xd0
        )
        precondition(probe.addressText == "0x70")
        precondition(probe.isPresent)

        let transfer = TimeCardI2CTransferSnapshot(
            address: 0x48,
            length: 4,
            controllerStatus: 0xc0,
            interruptStatus: 0xd0,
            data: [0x12, 0x34, 0x41, 0x00]
        )
        precondition(transfer.addressText == "0x48")
        precondition(transfer.dataHex == "12 34 41 00")
        precondition(transfer.asciiText == ".4A.")
        precondition(transfer.hexDumpLines == ["0000: 12 34 41 00"])

        let uartObservation = TimeCardUARTObservation(
            port: .gnss,
            timeoutMilliseconds: 100,
            flags: 3,
            lineStatus: 1
        )
        precondition(uartObservation.isPresent)
        precondition(uartObservation.hasActivity)
        precondition(uartObservation.lineStatusText == "0x01")
        precondition(uartObservation.summary == "GNSS: activity, LSR 0x01")

        let uartRead = TimeCardUARTReadResult(
            port: .nmea,
            timeoutMilliseconds: 100,
            lineStatus: 1,
            data: Array("$GPGGA*00\r\n".utf8)
        )
        precondition(uartRead.port.label == "NMEA")
        precondition(uartRead.byteCount == 11)
        precondition(uartRead.lineStatusText == "0x01")
        precondition(uartRead.dataHex.hasPrefix("24 47 50"))

        let uartWrite = TimeCardUARTWriteResult(
            port: .gnss,
            timeoutMilliseconds: 100,
            lineStatus: 0x20,
            requestedByteCount: 8,
            byteCount: 8
        )
        precondition(uartWrite.complete)
        precondition(uartWrite.lineStatusText == "0x20")
        precondition(uartWrite.summary == "GNSS: wrote 8/8 byte(s), LSR 0x20")

        let mux = TimeCardI2CMuxSnapshot(
            isPresent: true,
            channelMask: 0x02,
            controllerStatus: 0xc0,
            interruptStatus: 0xd0
        )
        precondition(mux.isPresent)
        precondition(mux.channelMask == 0x02)

        let led = TimeCardLEDState(
            led: .sma1,
            flags: (1 << 0) | (1 << 1),
            red: 0,
            green: 165,
            blue: 30,
            globalCurrent: 96,
            muxChannelMask: 0x02,
            controllerStatus: 0xc0,
            interruptStatus: 0xd0,
            openOutputMask: 0,
            shortOutputMask: 0
        )
        precondition(led.led.label == "SMA 1")
        precondition(led.isPresent)
        precondition(led.isEnabled)
        precondition(!led.faultStateValid)
        precondition(led.rgbText == "0/165/30")

        let art = TimeCardDeviceSnapshot(
            service: TimeCardServiceDescriptor(id: 0x5678),
            abiVersion: 7,
            driverVersion: 2,
            vendorID: 0x1ad7,
            deviceID: 0xa000,
            pciRevision: 0,
            boardProfile: 3,
            layout: 3,
            advertisedMSIXVectors: 0,
            barSize: 0x0200_0000,
            clockOffset: 0x0100_0000,
            todOffset: 0,
            capabilities: 0x7,
            validFields: 0x1,
            clockVersion: 0x0100_0000,
            clockStatus: 0,
            clockSelect: 0,
            todVersion: 0,
            todStatus: 0,
            utcStatus: 0,
            leap: 0,
            gnssStatus: 0,
            satellites: 0,
            cardSeconds: 0,
            cardNanoseconds: 0,
            systemTimeBeforeNanoseconds: 20_000,
            systemTimeAfterNanoseconds: 20_100
        )
        precondition(art.boardName == "Orolia/Safran ART")
        precondition(art.layoutName == "ART")
        precondition(art.clockInSync == nil)
        precondition(!art.capabilityNames.contains("ToD"))
        precondition(!art.todTelemetryAvailable)
        precondition(!art.gnssTelemetryAvailable)

        let temperatureFlags: UInt32 = (1 << 0) | (1 << 1) |
            (1 << 3) | (1 << 7)
        let humidityFlags: UInt32 = temperatureFlags | (1 << 2) |
            (1 << 6) | (1 << 9)
        let pressureFlags: UInt32 = temperatureFlags | (1 << 2) |
            (1 << 9) | (1 << 10) | (1 << 11)
        let imuFlags: UInt32 = (1 << 0) | (1 << 12)
        let humidity = TimeCardSensorReading(
            kind: .sht3x,
            flags: humidityFlags,
            muxChannelMask: 2,
            address: 0x44,
            temperatureMilliCelsius: 34_200,
            humidityMilliPercent: 42_800,
            pressureRaw: 0,
            raw0: 29_657,
            raw1: 28_049,
            raw2: 0
        )
        let pressure = TimeCardSensorReading(
            kind: .icp10100,
            flags: pressureFlags,
            muxChannelMask: 4,
            address: 0x63,
            temperatureMilliCelsius: 32_000,
            humidityMilliPercent: 0,
            pressureRaw: 11_477_003,
            raw0: 11_477_003,
            raw1: 28_836,
            raw2: 0x08
        )
        let imu = TimeCardSensorReading(
            kind: .bno08x,
            flags: imuFlags,
            muxChannelMask: 8,
            address: 0x4a,
            temperatureMilliCelsius: 0,
            humidityMilliPercent: 0,
            pressureRaw: 0,
            raw0: 0,
            raw1: 0xc0,
            raw2: 0xd0
        )
        let sensors = TimeCardSensorSnapshot(
            flags: 3,
            boardProfile: 2,
            capabilities: (1 << 3) | (1 << 4) | (1 << 5) | (1 << 6),
            muxChannelMask: 0,
            restoredMuxChannelMask: 0,
            controllerStatus: 0xc0,
            interruptStatus: 0xd0,
            icp10100Otp: [10_000, 20_000, 30_000, 4_000],
            readings: [humidity, pressure, imu]
        )
        precondition(sensors.isPresent)
        precondition(sensors.isValid)
        precondition(sensors.muxWasRestored)
        precondition(sensors.validReadings.count == 2)
        precondition(sensors.capabilityNames == [
            "BNO08x", "LM75B", "SHT3x", "ICP-10100",
        ])
        precondition(abs((sensors.pressurePascals ?? 0) - 101_324.9985) < 0.01)
        precondition(abs((sensors.dewPointCelsius ?? 0) - 19.758) < 0.01)
        precondition(imu.isIMU)
        precondition(imu.isPresent)
        precondition(!imu.isValid)

        print("Time Card Control Center model tests passed")
    }
}
