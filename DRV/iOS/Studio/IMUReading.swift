// SPDX-License-Identifier: BSD-3-Clause
import Foundation
import simd

enum IMUSource: String {
    case demo, device, card

    static func initial(connected: Bool, isPhone: Bool) -> Self {
        if connected { return .card }
        return isPhone ? .device : .demo
    }
}

// The gateway sends physical units and the same sensor axes as the desktop.
struct IMUReading: Codable {
    let chip: String
    let quaternion: MotionQuaternion
    var wiwi = false
    var acceleration, linear, gravity, gyro, magnetic: MotionVector?
    var temperature: Double?
    var calibration: Int?

    var valid: Bool {
        guard quaternion.normalized != nil, !chip.isEmpty, chip.count <= 40,
              temperature?.isFinite != false,
              calibration.map({ (0...3).contains($0) }) ?? true else { return false }
        return [acceleration, linear, gravity, gyro, magnetic].compactMap { $0 }
            .allSatisfy { $0.magnitude.isFinite && $0.magnitude < 1e7 }
    }

    var frame: MotionFrame { wiwi && chip == "BNO08x" ? .wiwi : .sensor }

    static func isRecent(received: Date?, now: Date, interval: Int) -> Bool {
        guard let received else { return false }
        return (0...Double(interval + 4)).contains(now.timeIntervalSince(received))
    }

    static func demo(seconds t: Double) -> Self {
        let roll = 0.28 * sin(t * 0.6), pitch = 0.46 * sin(t * 0.38), yaw = 0.15 * cos(t * 0.45)
        let q = simd_quatd(angle: yaw, axis: [0, 0, 1])
            * simd_quatd(angle: pitch, axis: [0, 1, 0])
            * simd_quatd(angle: roll, axis: [1, 0, 0])
        let gravity = q.inverse.act([0, 0, 9.80665])
        let linear = SIMD3(0.12 * sin(t * 3), 0.04 * cos(t * 7), 0.08 * sin(t * 5))
        let dp = 0.46 * 0.38 * cos(t * 0.38), dy = -0.15 * 0.45 * sin(t * 0.45)
        let rate = SIMD3(0.28 * 0.6 * cos(t * 0.6) - dy * sin(pitch),
                         dp * cos(roll) + dy * sin(roll) * cos(pitch),
                         -dp * sin(roll) + dy * cos(roll) * cos(pitch))
        return .init(chip: "Simulated IMU", quaternion: .init(x: q.imag.x, y: q.imag.y, z: q.imag.z, w: q.real),
                     acceleration: .init(gravity + linear), linear: .init(linear), gravity: .init(gravity),
                     gyro: .init(rate * (180 / .pi)), magnetic: .init(q.inverse.act([24, -6, 41])),
                     temperature: 28.5 + 0.4 * sin(t * 0.25), calibration: 3)
    }
}

extension MotionVector {
    init(_ v: SIMD3<Double>) { self.init(x: v.x, y: v.y, z: v.z) }
}
