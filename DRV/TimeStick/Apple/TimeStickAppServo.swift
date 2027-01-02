import Foundation

/// App controllers. Offset is local minus reference in ns; positive ppb speeds up the clock.
/// These implementations are independent controllers, not linuxptp implementations.
struct TimeStickAppServoConfig: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable { case pi, linreg, kalman, adaptive }
    var kind: Kind = .pi
    var kp: Double = 0.7
    var ki: Double = 0.1
    var window: Int = 16
    var maxPpb: Int = 100_000
    var maxStepPpb: Int = 10_000
    var outlierNs: Double = 1_000_000
    var measurementNoiseNs: Double = 100
    var processNoisePpb: Double = 10
    var lockThresholdNs: Double = 100
    var lockSamples: Int = 10
    var dictionary: [String: Any] { ["kind":kind.rawValue,"kp":kp,"ki":ki,"window":window,
        "maxPpb":maxPpb,"maxStepPpb":maxStepPpb,"outlierNs":outlierNs,
        "measurementNoiseNs":measurementNoiseNs,"processNoisePpb":processNoisePpb,
        "lockThresholdNs":lockThresholdNs,"lockSamples":lockSamples] }
    func validated() throws -> Self {
        guard kp.isFinite,(0...10).contains(kp),ki.isFinite,(0...10).contains(ki),
              (4...128).contains(window),(1...100_000).contains(maxPpb),
              (1...10_000).contains(maxStepPpb),maxStepPpb<=maxPpb,
              outlierNs.isFinite,(1...1_000_000).contains(outlierNs),
              measurementNoiseNs.isFinite,(0.1...1_000_000).contains(measurementNoiseNs),
              processNoisePpb.isFinite,(0.001...100_000).contains(processNoisePpb),
              lockThresholdNs.isFinite,(0.1...outlierNs).contains(lockThresholdNs),
              (1...1000).contains(lockSamples) else { throw TimeStickAppServoError("Servo settings are outside the supported limits.") }
        return self
    }
    static func parse(_ value: [String: Any]) throws -> Self {
        guard Set(value.keys)==Set(Self().dictionary.keys) else {throw TimeStickAppServoError("Provide a complete servo configuration.")}
        return try JSONDecoder().decode(Self.self,from:JSONSerialization.data(withJSONObject:value)).validated()
    }
}
struct TimeStickAppServoError: LocalizedError {
    let message: String
    init(_ message: String) {self.message=message}
    var errorDescription: String? {message}
}

/// Value semantics make each proposal transactional. Only a matched readback ACK
/// commits a proposal. Device timestamps supply dt; host arrival is only a freshness check.
struct TimeStickAppServo: Sendable {
    let config: TimeStickAppServoConfig
    private(set) var appliedPpb: Int32 = 0
    private(set) var effectivePpb: Double = 0
    private(set) var goodSamples = 0
    private var previousTime: Double?
    private var applyDelay: Double = 0
    private var previousEffective: Double = 0
    private var integral = 0.0, integratedCorrection = 0.0, phase = 0.0, drift = 0.0, noise = 0.0
    private var p00 = 1e12, p01 = 0.0, p11 = 1e8
    private var history: [(Double,Double)] = []
    private var requested: Int32?
    init(config: TimeStickAppServoConfig) throws {self.config=try config.validated()}
    static func addend(_ ppb: Int32) -> UInt32 {
        UInt32(Int64(0x80000000) + Int64(0x80000000)*Int64(ppb)/1_000_000_000)
    }
    mutating func propose(time: Double, offset: Double, initialInterval: Double) throws -> Int32 {
        guard requested==nil,time.isFinite,offset.isFinite,abs(offset)<=config.outlierNs,
              initialInterval.isFinite,(0.25...1).contains(initialInterval) else {
            throw TimeStickAppServoError("Invalid or rejected servo measurement. Stop and check the reference.")
        }
        let dt=previousTime.map {time-$0} ?? initialInterval
        guard dt>0,dt<=2 else {throw TimeStickAppServoError("Servo measurement time is stale or non-monotonic.")}
        let controlledPhase=previousTime == nil ? 0 : previousEffective*min(dt,applyDelay)+effectivePpb*max(0,dt-applyDelay)
        integratedCorrection+=controlledPhase
        let first=previousTime==nil
        let proportional=min(config.kp,0.8/dt)
        var target: Double
        switch config.kind {
        case .linreg:
            history.append((time,offset-integratedCorrection))
            if history.count>config.window {history.removeFirst()}
            let n=Double(history.count),mt=history.reduce(0){$0+$1.0}/n,my=history.reduce(0){$0+$1.1}/n
            let denominator=history.reduce(0){$0+pow($1.0-mt,2)}
            let slope=denominator>0 ? history.reduce(0){$0+($1.0-mt)*($1.1-my)}/denominator : -effectivePpb
            target = -slope-proportional*offset
        case .kalman:
            if first {phase=offset;drift = -effectivePpb}
            else {phase+=drift*dt+controlledPhase}
            let d=first ? 0:dt,q=pow(config.processNoisePpb,2),r=pow(config.measurementNoiseNs,2)
            let a=p00+2*d*p01+d*d*p11+q*d*d*d/3,b=p01+d*p11+q*d*d/2,c=p11+q*d
            let k0=a/(a+r),k1=b/(a+r),innovation=offset-phase
            phase+=k0*innovation;drift+=k1*innovation
            // Joseph form preserves covariance symmetry and nonnegative variance.
            p00=(1-k0)*(1-k0)*a+k0*k0*r
            p01=(1-k0)*(b-k1*a)+k0*k1*r
            p11=max(0,c-2*k1*b+k1*k1*(a+r))
            target = -drift-proportional*phase
        case .pi, .adaptive:
            if config.kind == .adaptive {
                // Remove phase movement from acknowledged clock corrections,
                // then detrend oscillator frequency before estimating noise.
                // Acquisition and constant drift must not suppress loop gain.
                history.append((time,offset-integratedCorrection))
                if history.count>16 {history.removeFirst()}
                if history.count>=4 {
                    let n=Double(history.count)
                    let mt=history.reduce(0){$0+$1.0}/n,my=history.reduce(0){$0+$1.1}/n
                    let denominator=history.reduce(0){$0+pow($1.0-mt,2)}
                    let slope=history.reduce(0){$0+($1.0-mt)*($1.1-my)}/denominator
                    let variance=history.reduce(0){$0+pow($1.1-my-slope*($1.0-mt),2)}/(n-2)
                    noise=0.9*noise+0.1*sqrt(max(0,variance))
                }
            }
            phase=offset
            let gain=config.kind == .adaptive ? max(0.1,1/(1+noise/config.measurementNoiseNs)):1
            let kp=min(config.kp*gain,0.8/dt),ki=min(config.ki*gain,0.2/(dt*dt))
            let candidate=integral-ki*offset*dt,raw=candidate-kp*offset
            let lower=max(-Double(config.maxPpb),Double(appliedPpb)-Double(config.maxStepPpb))
            let upper=min(Double(config.maxPpb),Double(appliedPpb)+Double(config.maxStepPpb))
            // Conditional integration covers both absolute and per-exchange saturation.
            if (lower...upper).contains(raw) || raw>upper && offset>0 || raw<lower && offset<0 {integral=max(-Double(config.maxPpb),min(Double(config.maxPpb),candidate))}
            target=integral-kp*offset
        }
        guard target.isFinite,p00.isFinite,p01.isFinite,p11.isFinite else {throw TimeStickAppServoError("Servo estimator became non-finite.")}
        let lower=max(-Double(config.maxPpb),Double(appliedPpb)-Double(config.maxStepPpb))
        let upper=min(Double(config.maxPpb),Double(appliedPpb)+Double(config.maxStepPpb))
        let result=Int32(max(lower,min(upper,target)).rounded())
        goodSamples=abs(offset)<=config.lockThresholdNs ? min(config.lockSamples,goodSamples+1):0
        previousTime=time;requested=result
        return result
    }
    mutating func acknowledge(ppb: Int32, addend: UInt32, applicationDelayNs: UInt32) throws {
        guard requested==ppb,addend==Self.addend(ppb),applicationDelayNs<=2_000_000_000 else {
            throw TimeStickAppServoError("Servo correction readback did not match the request.")
        }
        previousEffective=effectivePpb
        effectivePpb=Double(Int64(addend)-Int64(0x80000000))*1e9/Double(0x80000000)
        appliedPpb=ppb;applyDelay=Double(applicationDelayNs)/1e9;requested=nil
    }
}
