//
//  EventTapThread.swift
//  DisplayTuner
//
//  Görev: Event tap'leri (ters kaydırma, mouse tuşları) ana iş parçacığından bağımsız kendi iş parçacığında çalıştırır.
//  Kararlar: D-170  (bkz. AGENT_BRIEF.md)
//
//  Tap'ler ana run loop'tayken ana iş parçacığı meşgul olduğunda (ör. büyük disk ağacı güncellemesi) olaylara cevap
//  veremiyordu; macOS tap'i zaman aşımıyla devre dışı bırakıyor ve tekerlek ters çevrilmeden geçiyordu.
//

import CoreGraphics
import Foundation

final class EventTapThread: Thread, @unchecked Sendable {
    static let shared: EventTapThread = {
        let thread = EventTapThread()
        thread.name = "com.muhammed.DisplayTuner.eventTaps"
        thread.qualityOfService = .userInteractive
        thread.start()
        thread.ready.wait()
        return thread
    }()

    private let ready = DispatchSemaphore(value: 0)
    private var runLoop: CFRunLoop?

    override func main() {
        let loop = CFRunLoopGetCurrent()
        runLoop = loop
        // Kaynak yokken run loop hemen döner; çok uzak bir zamanlayıcı onu canlı tutar.
        let keepAlive = CFRunLoopTimerCreateWithHandler(nil, .greatestFiniteMagnitude, 0, 0, 0) { _ in }
        CFRunLoopAddTimer(loop, keepAlive, .commonModes)
        ready.signal()
        while true { CFRunLoopRun() }
    }

    func add(_ source: CFRunLoopSource) {
        CFRunLoopAddSource(runLoop, source, .commonModes)
        CFRunLoopWakeUp(runLoop)
    }

    func remove(_ source: CFRunLoopSource) {
        CFRunLoopRemoveSource(runLoop, source, .commonModes)
    }
}

/// Tap geri çağrısına `refcon` olarak verilir: tap kapanırsa yeniden açmak ve sahibine haber vermek için.
final class EventTapBox: @unchecked Sendable {
    var port: CFMachPort?
    let onButton: (@Sendable (Int64) -> Void)?

    init(onButton: (@Sendable (Int64) -> Void)? = nil) {
        self.onButton = onButton
    }

    /// Zaman aşımı / kullanıcı girişi nedeniyle kapanan tap'i yeniden açar.
    static func reenableIfNeeded(_ type: CGEventType, _ refcon: UnsafeMutableRawPointer?) -> Bool {
        guard type == .tapDisabledByTimeout || type == .tapDisabledByUserInput else { return false }
        if let refcon, let port = Unmanaged<EventTapBox>.fromOpaque(refcon).takeUnretainedValue().port {
            CGEvent.tapEnable(tap: port, enable: true)
        }
        return true
    }
}
