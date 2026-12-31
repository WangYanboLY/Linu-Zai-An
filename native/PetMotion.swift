import AppKit

/// Machine-wide CPU time only. No process list, windows or application activity.
struct MachineBreath {
    struct Sample {
        let user, system, idle, nice: UInt32
        static func current() -> Sample? {
            let host = mach_host_self()
            defer { mach_port_deallocate(mach_task_self_, host) }
            var info = host_cpu_load_info_data_t()
            let length = MemoryLayout.size(ofValue:info) / MemoryLayout<integer_t>.stride
            var count = mach_msg_type_number_t(length)
            let result = withUnsafeMutablePointer(to:&info) { pointer in
                pointer.withMemoryRebound(to:integer_t.self,capacity:length) {
                    host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
                }
            }
            guard result == KERN_SUCCESS, count >= length else { return nil }
            let t = info.cpu_ticks
            return Sample(user:t.0, system:t.1, idle:t.2, nice:t.3)
        }

        func usage(since old:Sample) -> Double? {
            let busy = Double(user &- old.user) + Double(system &- old.system) + Double(nice &- old.nice)
            let total = busy + Double(idle &- old.idle)
            return total > 0 ? busy / total : nil
        }
    }

    private var previous: Sample?
    private var previousTarget = 0.0
    private var sampledAt: TimeInterval?
    private(set) var percent: Int?
    private(set) var pressure = 0.0

    // Piggyback on the existing refresh. A burst of events cannot speed up sampling.
    mutating func update(at now:TimeInterval, enabled:Bool, read:() -> Sample? = Sample.current) {
        guard enabled else { self = MachineBreath(); return }
        let elapsed = sampledAt.map { now - $0 } ?? .infinity
        guard elapsed >= 2.5 else { return }
        let current = read()
        defer { sampledAt = now; previous = current }
        guard elapsed < 20, let previous, let load = current?.usage(since:previous) else {
            percent = nil
            pressure = 0
            previousTarget = 0
            return
        }
        percent = Int((100*load).rounded())
        // Ignore ordinary fluctuations and take about 15 s to respond to sustained load.
        let target = min(1,max(0,(load-0.28)/0.57))
        pressure += (min(target,previousTarget)-pressure) * (1-exp(-elapsed/15))
        previousTarget = target
    }

    func halfCycle(asleep:Bool, working:Bool) -> Int {
        let base = asleep ? 14 : (working ? 7 : 10)
        let span = asleep ? 3 : (working ? 2 : 4)
        return base - Int((Double(span) * pressure).rounded())
    }
}

/// Decides the pet's pose. It breathes faster while conversations run, hops when asked
/// and falls asleep when nothing has been running for a while.
@MainActor
final class PetMotion: ObservableObject {
    @Published private(set) var pose = PetPose()

    var needsAttention = false {
        didSet {
            if needsAttention && !oldValue && permitsMotion {
                gesture = 1
                gestureUntil = tick + 8
                nextGesture = tick + 70
                wake()
            }
        }
    }
    var isWorking = false {
        didSet { if isWorking { wake() } }
    }

    static var machine = MachineBreath()
    private var breathChange = 0
    private var exhaling = false
    private static let interval = 0.1
    private static let ticksUntilSleep = 200
    private static let hop = [1, 3, 4, 4, 3, 1, 0]
    private static let ticksHappy = 12

    private var timer: Timer?
    private var tick = 0
    private var nextBlink = 20
    private var lastAwake = 0
    private var landed = -PetMotion.ticksHappy
    private var jumps: [Int] = []
    private var nextGesture = 65
    private var gestureUntil = 0
    private var gesture = 0
    private var permitsMotion: Bool {
        (UserDefaults.standard.object(forKey: "assistant.motion") as? Bool ?? true) &&
        !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    init() {
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.advance() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    deinit { timer?.invalidate() }

    func hop(times: Int = 1) {
        wake()
        guard timer != nil, permitsMotion, jumps.isEmpty else { return }
        jumps = Array(repeatElement(Self.hop, count: times).joined())
    }

    private func wake() {
        lastAwake = tick
    }

    private func advance() {
        tick += 1
        var next = PetPose()
        guard permitsMotion else {
            jumps.removeAll()
            if next != pose { pose = next }
            return
        }
        if tick >= nextGesture {
            // A brief look around, or a smaller thinking tilt while work is running.
            gesture = needsAttention ? 2 : (isWorking ? 1 : Int.random(in: 1...2))
            gestureUntil = tick + (isWorking ? 5 : 8)
            nextGesture = tick + Int.random(in: 75...150)
        }
        if tick < gestureUntil { next.gesture = gesture }
        if !jumps.isEmpty {
            next.lift = jumps.removeFirst()
            next.bent = next.lift == 0
            landed = tick
        } else {
            next.asleep = !isWorking && tick - lastAwake > Self.ticksUntilSleep
            // Only change the tempo at the end of a breath. One row, no extra hops.
            if tick >= breathChange {
                exhaling.toggle()
                let baseline = next.asleep ? 14 : (isWorking ? 4 : 8)
                let half = Self.machine.percent == nil ? baseline :
                    Self.machine.halfCycle(asleep:next.asleep, working:isWorking)
                breathChange = tick + half
            }
            next.bent = exhaling
            if next.asleep {
                next.dream = (tick / 7) % 4
            } else if tick >= nextBlink {
                next.eyesClosed = true
                if tick > nextBlink { nextBlink = tick + Int.random(in: 25...60) }
            }
        }
        next.happy = tick - landed < Self.ticksHappy
        if next != pose { pose = next }
    }
}
