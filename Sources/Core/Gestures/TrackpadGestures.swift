import AppKit
import Foundation
import OSLog
import Synchronization

/// One finger on the trackpad. Position is normalized: 0…1, origin at the bottom left.
public struct TrackpadTouch: Sendable, Equatable {
    public var id: Int32
    public var x: Float
    public var y: Float

    public init(id: Int32, x: Float, y: Float) {
        self.id = id
        self.x = x
        self.y = y
    }
}

/// What happened between the first finger touching the trackpad and the last one lifting.
public struct TouchSequence: Sendable, Equatable {
    /// The most fingers on the trackpad at once.
    public var fingers: Int
    public var duration: Double
    /// The farthest any finger moved from where it landed, in normalized units.
    public var movement: Float

    public init(fingers: Int, duration: Double, movement: Float) {
        self.fingers = fingers
        self.duration = duration
        self.movement = movement
    }

    /// Short and nearly still: a tap rather than a swipe, a pinch or a resting hand.
    public var isTap: Bool {
        duration <= Self.maxTapDuration && movement <= Self.maxTapMovement
    }

    public static let maxTapDuration = 0.35
    /// About 5 % of the trackpad's width.
    public static let maxTapMovement: Float = 0.05
}

/// Turns raw multitouch frames into touch sequences. Pure; one per trackpad.
public struct TouchSequenceDetector: Sendable {
    private var start: Double?
    private var lastTime: Double = 0
    private var fingers = 0
    private var origins: [Int32: (x: Float, y: Float)] = [:]
    private var movement: Float = 0

    /// A pause this long means the "all fingers lifted" frame was missed.
    static let staleGap = 1.0

    public init() {}

    /// Feeds one frame; returns the finished sequence when the last finger lifts.
    public mutating func process(_ touches: [TrackpadTouch], at time: Double) -> TouchSequence? {
        if start != nil, time - lastTime > Self.staleGap { reset() }
        lastTime = time

        guard !touches.isEmpty else {
            guard let start else { return nil }
            let sequence = TouchSequence(fingers: fingers, duration: time - start, movement: movement)
            reset()
            return sequence
        }

        if start == nil { start = time }
        fingers = max(fingers, touches.count)
        for touch in touches {
            if let origin = origins[touch.id] {
                let dx = touch.x - origin.x, dy = touch.y - origin.y
                movement = max(movement, (dx * dx + dy * dy).squareRoot())
            } else {
                origins[touch.id] = (touch.x, touch.y)
            }
        }
        return nil
    }

    private mutating func reset() {
        start = nil
        fingers = 0
        origins = [:]
        movement = 0
    }
}

/// Global trackpad gestures that macOS itself does not offer (a five-finger tap).
///
/// Uses the private `MultitouchSupport.framework` (as BetterTouchTool does), loaded with
/// `dlopen`: there is no public API for raw touches outside your own windows. Devices are
/// opened only while someone listens. A private API may change in a macOS update: then
/// `isAvailable` is false and the feature's shortcut still works.
@MainActor
public final class TrackpadGestureService {
    public struct Token: Hashable, Sendable { fileprivate let id = UUID() }

    private var handlers: [Token: (fingers: Int, action: @MainActor () -> Void)] = [:]
    private let monitor: MultitouchMonitor?
    private var wakeObserver: NSObjectProtocol?
    private let log = Logger(subsystem: AppInfo.bundleIdentifier, category: "gestures")

    /// `usesDevices: false` in tests: nothing touches the system, use `deliver(_:)`.
    public init(usesDevices: Bool = true) {
        monitor = usesDevices ? MultitouchMonitor.make() : nil
        monitor?.onSequence = { [weak self] sequence in
            Task { @MainActor in self?.deliver(sequence) }
        }
    }

    public var isAvailable: Bool { monitor != nil }
    public var activeHandlerCount: Int { handlers.count }

    /// Calls `action` on a tap with exactly `fingers` fingers until `remove(_:)`.
    public func onTap(fingers: Int, _ action: @escaping @MainActor () -> Void) -> Token {
        let token = Token()
        handlers[token] = (fingers, action)
        updateMonitoring()
        return token
    }

    public func remove(_ token: Token) {
        handlers[token] = nil
        updateMonitoring()
    }

    /// A finished touch sequence (from the trackpad, or from a test).
    public func deliver(_ sequence: TouchSequence) {
        // Finger counts and timings are not private; logged to tune the thresholds.
        if sequence.fingers >= 5 {
            log.notice("""
            Touch: \(sequence.fingers) fingers, \(Int(sequence.duration * 1000)) ms, \
            moved \(sequence.movement, format: .fixed(precision: 3)), tap \(sequence.isTap)
            """)
        }
        guard sequence.isTap else { return }
        for handler in handlers.values where handler.fingers == sequence.fingers {
            handler.action()
        }
    }

    private func updateMonitoring() {
        guard let monitor else { return }
        if handlers.isEmpty {
            guard monitor.isRunning else { return }
            monitor.stop()
            if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
            wakeObserver = nil
            log.notice("Trackpad monitoring stopped")
        } else {
            guard !monitor.isRunning else { return }
            let count = monitor.start()
            // Devices stop delivering frames after sleep; reopening them is the usual fix.
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.restart() }
            }
            log.notice("Trackpad monitoring started: \(count) device(s)")
        }
    }

    private func restart() {
        guard let monitor, monitor.isRunning else { return }
        monitor.stop()
        let count = monitor.start()
        log.notice("Trackpad monitoring restarted after wake: \(count) device(s)")
    }
}

/// The `MultitouchSupport` side. Frames arrive on a private thread of the framework.
final class MultitouchMonitor: @unchecked Sendable {
    private typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
    private typealias DeviceCall = @convention(c) (UnsafeMutableRawPointer) -> Void
    private typealias DeviceStart = @convention(c) (UnsafeMutableRawPointer, Int32) -> Void
    /// (device, touches, count, timestamp, frame, refcon). Counts are read as 32-bit, which is
    /// right whether the framework declares them `int` or `size_t`.
    fileprivate typealias FrameCallback = @convention(c) (
        UnsafeMutableRawPointer?, UnsafeRawPointer?, Int32, Double, Int32, UnsafeMutableRawPointer?
    ) -> Void
    private typealias Register = @convention(c) (UnsafeMutableRawPointer, FrameCallback, UnsafeMutableRawPointer?) -> Void
    private typealias Unregister = @convention(c) (UnsafeMutableRawPointer, FrameCallback) -> Void

    /// Layout of the framework's `MTTouch` (stable for many years): 96 bytes.
    private static let touchStride = 96
    private static let pathIndexOffset = 16
    private static let stageOffset = 20
    private static let positionOffset = 32
    /// Stages from this one on mean the finger has lifted (lingering / out of range).
    private static let liftedStage: Int32 = 7

    private let createList: CreateList
    private let register: Register
    private let unregister: Unregister
    private let deviceStart: DeviceStart
    private let deviceStop: DeviceCall

    /// Shared with the framework's thread.
    private struct State {
        var detectors: [UInt: TouchSequenceDetector] = [:]
        var running = false
    }

    private let state = Mutex(State())
    /// Touched only by `start()`/`stop()`, which the main actor calls.
    nonisolated(unsafe) private var devices: [UnsafeMutableRawPointer] = []
    nonisolated(unsafe) private var list: CFArray?
    /// Set once before starting; read on the framework's thread.
    nonisolated(unsafe) var onSequence: (@Sendable (TouchSequence) -> Void)?

    private init(createList: CreateList, register: Register, unregister: Unregister,
                 start: DeviceStart, stop: DeviceCall) {
        self.createList = createList
        self.register = register
        self.unregister = unregister
        deviceStart = start
        deviceStop = stop
    }

    static func make() -> MultitouchMonitor? {
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let handle = dlopen(path, RTLD_NOW),
              let createList = dlsym(handle, "MTDeviceCreateList"),
              let register = dlsym(handle, "MTRegisterContactFrameCallbackWithRefcon"),
              let unregister = dlsym(handle, "MTUnregisterContactFrameCallback"),
              let start = dlsym(handle, "MTDeviceStart"),
              let stop = dlsym(handle, "MTDeviceStop")
        else {
            Logger(subsystem: AppInfo.bundleIdentifier, category: "gestures")
                .error("MultitouchSupport is not available")
            return nil
        }
        return MultitouchMonitor(
            createList: unsafeBitCast(createList, to: CreateList.self),
            register: unsafeBitCast(register, to: Register.self),
            unregister: unsafeBitCast(unregister, to: Unregister.self),
            start: unsafeBitCast(start, to: DeviceStart.self),
            stop: unsafeBitCast(stop, to: DeviceCall.self)
        )
    }

    var isRunning: Bool { state.withLock { $0.running } }

    /// Opens every trackpad; returns how many.
    @discardableResult
    func start() -> Int {
        guard let list = createList()?.takeRetainedValue() else { return 0 }
        let devices = (0..<CFArrayGetCount(list)).compactMap { UnsafeMutableRawPointer(mutating: CFArrayGetValueAtIndex(list, $0)) }
        self.list = list // keeps the devices alive
        self.devices = devices
        state.withLock {
            $0.detectors = [:]
            $0.running = true
        }
        // The monitor lives as long as the app (owned by AppContext), so an unretained refcon is safe.
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for device in devices {
            register(device, Self.frameCallback, refcon)
            deviceStart(device, 0)
        }
        return devices.count
    }

    func stop() {
        state.withLock {
            $0.running = false
            $0.detectors = [:]
        }
        for device in devices {
            unregister(device, Self.frameCallback)
            deviceStop(device)
        }
        devices = []
        list = nil
    }

    private static let frameCallback: FrameCallback = { device, touches, count, timestamp, _, refcon in
        guard let refcon, let device else { return }
        let monitor = Unmanaged<MultitouchMonitor>.fromOpaque(refcon).takeUnretainedValue()
        monitor.handleFrame(device: device, touches: touches, count: Int(count), timestamp: timestamp)
    }

    private func handleFrame(device: UnsafeMutableRawPointer, touches: UnsafeRawPointer?, count: Int, timestamp: Double) {
        var fingers: [TrackpadTouch] = []
        if let touches, count > 0 {
            fingers.reserveCapacity(count)
            for index in 0..<count {
                let base = touches + index * Self.touchStride
                let stage = base.loadUnaligned(fromByteOffset: Self.stageOffset, as: Int32.self)
                guard stage > 0, stage < Self.liftedStage else { continue }
                fingers.append(TrackpadTouch(
                    id: base.loadUnaligned(fromByteOffset: Self.pathIndexOffset, as: Int32.self),
                    x: base.loadUnaligned(fromByteOffset: Self.positionOffset, as: Float.self),
                    y: base.loadUnaligned(fromByteOffset: Self.positionOffset + 4, as: Float.self)
                ))
            }
        }
        let key = UInt(bitPattern: device)
        let sequence = state.withLock { state -> TouchSequence? in
            guard state.running else { return nil }
            var detector = state.detectors[key] ?? TouchSequenceDetector()
            let sequence = detector.process(fingers, at: timestamp)
            state.detectors[key] = detector
            return sequence
        }
        if let sequence { onSequence?(sequence) }
    }
}
