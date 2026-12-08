import Foundation
import IOKit
import IOKit.hid
import CorneVizCore

public enum HIDConnectionStatus: Equatable {
    case disconnected
    case connecting(String)
    case connected(deviceName: String, protocolSummary: String)
    case paused
    case error(String)
}

public struct VialUnlockState: Equatable {
    public let isLocked: Bool
    public let isUnlocking: Bool
    public let countdown: Int
    public let unlockKeys: Set<MatrixPos>

    public static let unlocked = VialUnlockState(isLocked: false, isUnlocking: false, countdown: 0, unlockKeys: [])
}

public struct ConnectedKeyboardSnapshot {
    public let deviceName: String
    public let viaProtocol: UInt16
    public let vialProtocol: UInt32?
    public let layout: KeyboardLayout?
    public let keymap: [[[UInt16]]]
    public let detectedKeycodeVersion: KeycodeVersion
}

/// Native macOS IOKit Raw HID client for VIA / Vial QMK keyboards (Usage Page 0xFF60, Usage 0x61).
/// Zero firmware modifications required: reads live dynamic keymap + polls switch matrix state.
public final class HIDKeyboardClient {
    public var onStatusChange: ((HIDConnectionStatus) -> Void)?
    public var onKeyboardLoaded: ((ConnectedKeyboardSnapshot) -> Void)?
    public var onMatrixUpdate: ((Set<MatrixPos>) -> Void)?
    public var onFirmwareLayerPush: ((Int) -> Void)?
    public var onVialUnlockStateChange: ((VialUnlockState) -> Void)?

    /// Fallback matrix dimensions when keyboard is VIA-only (no Vial embedded JSON).
    public var fallbackRows: Int = 8
    public var fallbackCols: Int = 7

    private let hidQueue = DispatchQueue(label: "com.corneviz.hid.io", qos: .userInteractive)
    private var runLoopThread: Thread?
    private var hidRunLoop: CFRunLoop?
    private var manager: IOHIDManager?

    private var activeDevice: IOHIDDevice?
    private var inputReportBuffer = [UInt8](repeating: 0, count: 64)

    // Request/response synchronization
    private let responseLock = NSLock()
    private var awaitingResponse = false
    private var expectedCommandByte: UInt8?
    private var lastResponse: [UInt8]?
    private let responseSemaphore = DispatchSemaphore(value: 0)

    private var pollTimer: DispatchSourceTimer?
    private var unlockPollTimer: DispatchSourceTimer?
    private var activeRows: Int = 8
    private var activeCols: Int = 7
    private var lastPressed: Set<MatrixPos>?
    private var isPaused = false
    private var isStopped = false
    private var isVialDevice = false
    private var isVialLocked = false
    private var vialUnlockInProgress = false
    private var vialUnlockKeys = Set<MatrixPos>()
    private var vialUnlockCounterMax: Int = 50

    public init() {}

    deinit {
        stop()
    }

    public func start() {
        isPaused = false
        isStopped = false
        guard runLoopThread == nil else {
            // Re-scan if already running
            hidQueue.async { [weak self] in self?.tryConnectExistingDevices() }
            return
        }

        let thread = Thread { [weak self] in
            self?.runHIDLoop()
        }
        thread.name = "CorneViz-IOHIDRunLoop"
        thread.qualityOfService = .userInteractive
        runLoopThread = thread
        thread.start()
    }

    public func pause() {
        isPaused = true
        hidQueue.async { [weak self] in
            guard let self else { return }
            self.cancelVialUnlockOnQueue()
            self.stopPolling()
            self.closeActiveDevice()
            self.emitStatus(.paused)
        }
    }

    public func resume() {
        isPaused = false
        emitStatus(.disconnected)
        hidQueue.async { [weak self] in
            self?.tryConnectExistingDevices()
        }
    }

    public func reloadKeymap() {
        hidQueue.async { [weak self] in
            guard let self, let device = self.activeDevice else { return }
            self.cancelVialUnlockOnQueue()
            self.stopPolling()
            self.initializeDevice(device)
        }
    }

    /// Initiates Vial's hardware unlock handshake (`0xFE 0x06`) and polls `0xFE 0x07` every 200ms
    /// (matching official `vial-gui`), with all matrix polling paused to avoid packet collisions.
    public func startVialUnlock() {
        hidQueue.async { [weak self] in
            guard let self, self.isVialDevice, self.activeDevice != nil else { return }
            guard !self.vialUnlockInProgress else { return }

            // Ensure zero matrix polling traffic while unlocking
            self.stopPolling()
            self.stopUnlockPolling()

            // Refresh unlock combo status first
            self.queryInitialVialUnlockStatus()
            guard self.isVialLocked else {
                self.startPolling()
                return
            }

            // Send CMD_VIAL_UNLOCK_START (0xFE, 0x06).
            // Note: Vial firmware suppresses normal keyboard output while unlock is in progress.
            _ = self.sendReceive([0xFE, 0x06], timeoutMs: 250)
            self.vialUnlockInProgress = true
            self.vialUnlockCounterMax = 50

            self.emitVialUnlockState(VialUnlockState(
                isLocked: true,
                isUnlocking: true,
                countdown: self.vialUnlockCounterMax,
                unlockKeys: self.vialUnlockKeys
            ))

            self.startUnlockPolling()
        }
    }

    /// Cancels an in-progress Vial unlock by sending `CMD_VIAL_LOCK` (`0xFE 0x08`),
    /// immediately restoring normal keyboard typing without unplugging.
    public func cancelVialUnlock() {
        hidQueue.async { [weak self] in
            self?.cancelVialUnlockOnQueue()
        }
    }

    private func cancelVialUnlockOnQueue() {
        stopUnlockPolling()
        guard isVialDevice, activeDevice != nil, vialUnlockInProgress else { return }
        // CMD_VIAL_LOCK (0xFE, 0x08) clears vial_unlock_in_progress and restores normal typing immediately
        _ = sendReceive([0xFE, 0x08], timeoutMs: 250)
        vialUnlockInProgress = false
        isVialLocked = true
        emitVialUnlockState(VialUnlockState(
            isLocked: true,
            isUnlocking: false,
            countdown: 0,
            unlockKeys: vialUnlockKeys
        ))
    }

    public func stop() {
        isStopped = true
        // Synchronously restore normal typing if app quits mid-unlock
        if vialUnlockInProgress, isVialDevice, activeDevice != nil {
            let group = DispatchGroup()
            group.enter()
            hidQueue.async { [weak self] in
                self?.cancelVialUnlockOnQueue()
                group.leave()
            }
            _ = group.wait(timeout: .now() + .milliseconds(300))
        }
        stopUnlockPolling()
        stopPolling()
        closeActiveDevice()
        if let rl = hidRunLoop {
            CFRunLoopStop(rl)
        }
        runLoopThread = nil
    }

    // MARK: - RunLoop & IOHIDManager

    private func runHIDLoop() {
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = mgr
        let matching: [String: Any] = [
            kIOHIDDeviceUsagePageKey: 0xFF60,
            kIOHIDDeviceUsageKey: 0x61
        ]
        IOHIDManagerSetDeviceMatching(mgr, matching as CFDictionary)

        let context = Unmanaged.passUnretained(self).toOpaque()

        IOHIDManagerRegisterDeviceMatchingCallback(mgr, { ctx, _, _, device in
            guard let ctx else { return }
            let client = Unmanaged<HIDKeyboardClient>.fromOpaque(ctx).takeUnretainedValue()
            client.handleDeviceMatched(device)
        }, context)

        IOHIDManagerRegisterDeviceRemovalCallback(mgr, { ctx, _, _, device in
            guard let ctx else { return }
            let client = Unmanaged<HIDKeyboardClient>.fromOpaque(ctx).takeUnretainedValue()
            client.handleDeviceRemoved(device)
        }, context)

        let rl = CFRunLoopGetCurrent()!
        self.hidRunLoop = rl
        IOHIDManagerScheduleWithRunLoop(mgr, rl, CFRunLoopMode.defaultMode.rawValue)

        let openRet = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        if openRet != kIOReturnSuccess {
            emitStatus(.error("HID Manager open failed (\(String(format: "0x%08X", openRet))). Check macOS Input Monitoring privacy settings."))
        } else {
            emitStatus(.disconnected)
        }

        CFRunLoopRun()

        IOHIDManagerUnscheduleFromRunLoop(mgr, rl, CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = nil
        self.hidRunLoop = nil
    }

    private func tryConnectExistingDevices() {
        guard !isPaused, let mgr = manager else { return }
        guard let cfSet = IOHIDManagerCopyDevices(mgr) else { return }
        let devices = (cfSet as NSSet).allObjects.compactMap { $0 as! IOHIDDevice? }
        guard let best = pickPreferredDevice(devices) else { return }
        if activeDevice == nil {
            connect(device: best)
        }
    }

    private func pickPreferredDevice(_ devices: [IOHIDDevice]) -> IOHIDDevice? {
        if devices.isEmpty { return nil }
        // Prioritize Corne / crkbd / Foostan VID 0x4653
        for dev in devices {
            let name = deviceName(dev).lowercased()
            let vid = deviceIntProperty(dev, key: kIOHIDVendorIDKey) ?? 0
            if name.contains("corne") || name.contains("crkbd") || vid == 0x4653 {
                return dev
            }
        }
        return devices.first
    }

    private func handleDeviceMatched(_ device: IOHIDDevice) {
        guard !isPaused else { return }
        hidQueue.async { [weak self] in
            guard let self else { return }
            if let existing = self.activeDevice {
                // Only replace if new device is specifically a Corne and existing isn't
                let newName = self.deviceName(device).lowercased()
                let curName = self.deviceName(existing).lowercased()
                let isNewCorne = newName.contains("corne") || newName.contains("crkbd")
                let isCurCorne = curName.contains("corne") || curName.contains("crkbd")
                guard isNewCorne && !isCurCorne else { return }
                self.stopPolling()
                self.closeActiveDevice()
            }
            self.connect(device: device)
        }
    }

    private func handleDeviceRemoved(_ device: IOHIDDevice) {
        hidQueue.async { [weak self] in
            guard let self else { return }
            if let active = self.activeDevice, CFEqual(active, device) {
                self.stopUnlockPolling()
                self.stopPolling()
                self.activeDevice = nil
                self.lastPressed = nil
                self.vialUnlockInProgress = false
                self.isVialLocked = false
                self.emitVialUnlockState(.unlocked)
                self.emitStatus(.disconnected)
                // See if another Raw HID keyboard is still plugged in
                self.tryConnectExistingDevices()
            }
        }
    }

    private func connect(device: IOHIDDevice) {
        let name = deviceName(device)
        emitStatus(.connecting(name))

        let openResult = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        guard openResult == kIOReturnSuccess else {
            if openResult == kIOReturnExclusiveAccess {
                emitStatus(.error("HID busy — close Vial/VIA desktop app & click Reconnect"))
            } else if openResult == kIOReturnNotPermitted {
                emitStatus(.error("HID permission denied — allow in System Settings > Privacy > Input Monitoring"))
            } else {
                emitStatus(.error("Unable to open \(name) (\(String(format: "0x%X", openResult)))"))
            }
            return
        }

        self.activeDevice = device
        let context = Unmanaged.passUnretained(self).toOpaque()
        inputReportBuffer.withUnsafeMutableBufferPointer { buf in
            IOHIDDeviceRegisterInputReportCallback(
                device,
                buf.baseAddress!,
                buf.count,
                { ctx, _, _, _, _, report, reportLength in
                    guard let ctx, reportLength > 0 else { return }
                    let client = Unmanaged<HIDKeyboardClient>.fromOpaque(ctx).takeUnretainedValue()
                    let bytes = Array(UnsafeBufferPointer(start: report, count: reportLength))
                    client.handleInputReport(bytes)
                },
                context
            )
        }

        if let rl = hidRunLoop {
            IOHIDDeviceScheduleWithRunLoop(device, rl, CFRunLoopMode.defaultMode.rawValue)
        }

        initializeDevice(device)
    }

    private func closeActiveDevice() {
        guard let device = activeDevice else { return }
        if let rl = hidRunLoop {
            IOHIDDeviceUnscheduleFromRunLoop(device, rl, CFRunLoopMode.defaultMode.rawValue)
        }
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        activeDevice = nil
        lastPressed = nil
    }

    // MARK: - Input Report Routing

    private func handleInputReport(_ bytes: [UInt8]) {
        responseLock.lock()
        let waiting = awaitingResponse
        let expected = expectedCommandByte
        if waiting {
            // Match either expected VIA command byte (or Vial 0xFE response which overwrites byte 0)
            if expected == nil || expected == 0xFE || bytes.first == expected || bytes.first == 0xFF {
                lastResponse = bytes
                awaitingResponse = false
                responseLock.unlock()
                responseSemaphore.signal()
                return
            }
        }
        responseLock.unlock()

        // Unsolicited custom QMK firmware layer-push packet: [0xAA, layer, ...] or [0xA0, layer, ...]
        if bytes.count >= 2 && (bytes[0] == 0xAA || bytes[0] == 0xA0) {
            let pushedLayer = Int(bytes[1])
            DispatchQueue.main.async { [weak self] in
                self?.onFirmwareLayerPush?(pushedLayer)
            }
        }
    }

    /// Sends a 32-byte Raw HID packet and waits synchronously (on `hidQueue`) for the reply.
    private func sendReceive(_ payload: [UInt8], timeoutMs: Int = 250) -> [UInt8]? {
        guard let device = activeDevice else { return nil }
        var packet = [UInt8](repeating: 0, count: 32)
        for i in 0..<min(payload.count, 32) {
            packet[i] = payload[i]
        }

        // Drain stale semaphore permits
        while responseSemaphore.wait(timeout: .now()) == .success {}

        responseLock.lock()
        lastResponse = nil
        expectedCommandByte = packet[0]
        awaitingResponse = true
        responseLock.unlock()

        let ret = packet.withUnsafeBufferPointer { buf in
            IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, buf.baseAddress!, 32)
        }
        guard ret == kIOReturnSuccess else {
            responseLock.lock()
            awaitingResponse = false
            responseLock.unlock()
            return nil
        }

        let waitResult = responseSemaphore.wait(timeout: .now() + .milliseconds(timeoutMs))
        responseLock.lock()
        let resp = (waitResult == .success) ? lastResponse : nil
        awaitingResponse = false
        responseLock.unlock()
        return resp
    }

    // MARK: - VIA / Vial Protocol Handshake & Keymap Download

    private func initializeDevice(_ device: IOHIDDevice) {
        let name = deviceName(device)

        // 1. Query VIA protocol version: [0x01] -> [0x01, hi, lo]
        var viaProtocol: UInt16 = 0x0009
        if let verResp = sendReceive([0x01], timeoutMs: 300), verResp.count >= 3, verResp[0] == 0x01 {
            viaProtocol = (UInt16(verResp[1]) << 8) | UInt16(verResp[2])
        }

        // 2. Probe Vial extension: [0xFE, 0x00] -> [vialProto(u32 LE), uid(u64 LE)]
        var vialProtocol: UInt32? = nil
        var parsedLayout: KeyboardLayout? = nil

        if let vialIdResp = sendReceive([0xFE, 0x00], timeoutMs: 250),
           vialIdResp.count >= 12,
           vialIdResp[0] != 0xFF {
            let proto = UInt32(vialIdResp[0])
                | (UInt32(vialIdResp[1]) << 8)
                | (UInt32(vialIdResp[2]) << 16)
                | (UInt32(vialIdResp[3]) << 24)
            // Sanity check Vial protocol version (1...20)
            if proto >= 1 && proto <= 20 {
                vialProtocol = proto
                parsedLayout = fetchVialEmbeddedLayout()
            }
        }

        let rows = parsedLayout?.rows ?? fallbackRows
        let cols = parsedLayout?.cols ?? fallbackCols
        self.activeRows = rows
        self.activeCols = cols

        // 3. Query layer count: [0x11] -> [0x11, count]
        var layerCount = 4
        if let lcResp = sendReceive([0x11], timeoutMs: 250), lcResp.count >= 2, lcResp[0] == 0x11 {
            let count = Int(lcResp[1])
            if count >= 1 && count <= 16 {
                layerCount = count
            }
        }

        // 4. Download dynamic keymap buffer: [0x12, offsetHi, offsetLo, size]
        let totalKeycodes = layerCount * rows * cols
        let totalBytes = totalKeycodes * 2
        var rawBuffer = [UInt8](repeating: 0, count: totalBytes)
        var readSucceeded = true

        var offset = 0
        while offset < totalBytes {
            let chunk = min(28, totalBytes - offset)
            let req: [UInt8] = [
                0x12,
                UInt8((offset >> 8) & 0xFF),
                UInt8(offset & 0xFF),
                UInt8(chunk)
            ]
            guard let resp = sendReceive(req, timeoutMs: 300),
                  resp.count >= 4 + chunk,
                  resp[0] == 0x12 else {
                readSucceeded = false
                break
            }
            for i in 0..<chunk {
                rawBuffer[offset + i] = resp[4 + i]
            }
            offset += chunk
        }

        var keymap: [[[UInt16]]] = []
        var flatSample: [UInt16] = []

        if readSucceeded {
            var byteIdx = 0
            for _ in 0..<layerCount {
                var layerGrid: [[UInt16]] = []
                for _ in 0..<rows {
                    var rowCodes: [UInt16] = []
                    for _ in 0..<cols {
                        let code = (UInt16(rawBuffer[byteIdx]) << 8) | UInt16(rawBuffer[byteIdx + 1])
                        rowCodes.append(code)
                        flatSample.append(code)
                        byteIdx += 2
                    }
                    layerGrid.append(rowCodes)
                }
                keymap.append(layerGrid)
            }
        } else {
            // Fallback: read per-key via id_dynamic_keymap_get_keycode (0x04)
            for l in 0..<layerCount {
                var layerGrid: [[UInt16]] = []
                for r in 0..<rows {
                    var rowCodes: [UInt16] = []
                    for c in 0..<cols {
                        if let resp = sendReceive([0x04, UInt8(l), UInt8(r), UInt8(c)], timeoutMs: 120),
                           resp.count >= 6, resp[0] == 0x04 {
                            let code = (UInt16(resp[4]) << 8) | UInt16(resp[5])
                            rowCodes.append(code)
                            flatSample.append(code)
                        } else {
                            rowCodes.append(0)
                        }
                    }
                    layerGrid.append(rowCodes)
                }
                keymap.append(layerGrid)
            }
        }

        let detectedVersion = KeycodeDecoder.detectVersion(
            viaProtocol: viaProtocol,
            vialProtocol: vialProtocol,
            sampleKeycodes: flatSample
        )

        let protoLabel: String
        if let vp = vialProtocol {
            protoLabel = "Vial v\(vp) • \(layerCount)L • \(rows)×\(cols)"
        } else {
            protoLabel = "VIA v\(viaProtocol) • \(layerCount)L • \(rows)×\(cols)"
        }

        let displayName = parsedLayout?.name ?? name
        let snapshot = ConnectedKeyboardSnapshot(
            deviceName: displayName,
            viaProtocol: viaProtocol,
            vialProtocol: vialProtocol,
            layout: parsedLayout,
            keymap: keymap,
            detectedKeycodeVersion: detectedVersion
        )

        self.isVialDevice = (vialProtocol != nil)
        self.isVialLocked = false
        self.vialUnlockInProgress = false
        self.vialUnlockKeys.removeAll()
        self.stopUnlockPolling()
        self.stopPolling()

        if self.isVialDevice {
            self.queryInitialVialUnlockStatus()
            // If keyboard was somehow left mid-unlock from a previous session, cleanly reset to locked
            // so normal typing works until user explicitly clicks Unlock Now.
            if self.vialUnlockInProgress {
                _ = self.sendReceive([0xFE, 0x08], timeoutMs: 250)
                self.vialUnlockInProgress = false
                self.isVialLocked = true
                self.emitVialUnlockState(VialUnlockState(
                    isLocked: true,
                    isUnlocking: false,
                    countdown: 0,
                    unlockKeys: self.vialUnlockKeys
                ))
            }
        } else {
            self.emitVialUnlockState(.unlocked)
        }

        DispatchQueue.main.async { [weak self] in
            self?.onKeyboardLoaded?(snapshot)
        }
        emitStatus(.connected(deviceName: displayName, protocolSummary: protoLabel))

        // Only poll switch matrix when unlocked (Vial suppresses matrix data while locked anyway,
        // and keeping HID quiet while locked prevents any packet race during unlock).
        if !self.isVialLocked {
            startPolling()
        }
    }

    private func queryInitialVialUnlockStatus() {
        // [0xFE, 0x05] -> [unlocked, in_progress, r0, c0, r1, c1, ... padded with 0xFF]
        guard let resp = sendReceive([0xFE, 0x05], timeoutMs: 250), resp.count >= 4 else {
            isVialLocked = false
            emitVialUnlockState(.unlocked)
            return
        }
        let unlocked = (resp[0] == 1)
        let inProgress = (resp[1] == 1)
        var keys = Set<MatrixPos>()
        var idx = 2
        while idx + 1 < resp.count {
            let r = resp[idx]
            let c = resp[idx + 1]
            if r == 0xFF || c == 0xFF { break }
            if Int(r) < activeRows && Int(c) < activeCols {
                keys.insert(MatrixPos(row: Int(r), col: Int(c)))
            }
            idx += 2
        }
        self.vialUnlockKeys = keys
        self.isVialLocked = !unlocked
        self.vialUnlockInProgress = inProgress
        emitVialUnlockState(VialUnlockState(
            isLocked: !unlocked,
            isUnlocking: inProgress,
            countdown: 0,
            unlockKeys: keys
        ))
    }

    private func emitVialUnlockState(_ unlockState: VialUnlockState) {
        DispatchQueue.main.async { [weak self] in
            self?.onVialUnlockStateChange?(unlockState)
        }
    }

    private func fetchVialEmbeddedLayout() -> KeyboardLayout? {
        // [0xFE, 0x01] -> size (uint32 LE)
        guard let sizeResp = sendReceive([0xFE, 0x01], timeoutMs: 250), sizeResp.count >= 4 else {
            return nil
        }
        let size = Int(UInt32(sizeResp[0])
            | (UInt32(sizeResp[1]) << 8)
            | (UInt32(sizeResp[2]) << 16)
            | (UInt32(sizeResp[3]) << 24))

        guard size > 16 && size <= 128 * 1024 else { return nil }

        let blockCount = (size + 31) / 32
        var compressed = Data()
        compressed.reserveCapacity(blockCount * 32)

        for block in 0..<blockCount {
            let b = UInt32(block)
            let req: [UInt8] = [
                0xFE, 0x02,
                UInt8(b & 0xFF),
                UInt8((b >> 8) & 0xFF),
                UInt8((b >> 16) & 0xFF),
                UInt8((b >> 24) & 0xFF)
            ]
            guard let chunk = sendReceive(req, timeoutMs: 250), chunk.count >= 32 else {
                return nil
            }
            compressed.append(contentsOf: chunk.prefix(32))
        }

        let trimmed = compressed.prefix(size)
        guard let jsonData = try? LZMADecoder.decompressAlone(trimmed) else {
            return nil
        }
        return try? KeyboardDefinitionParser.parseVIAOrVialDefinition(jsonData)
    }

    // MARK: - Dedicated Vial Unlock Polling (200ms, matches official vial-gui)

    private func startUnlockPolling() {
        stopUnlockPolling()
        let timer = DispatchSource.makeTimerSource(queue: hidQueue)
        timer.schedule(deadline: .now() + .milliseconds(200), repeating: .milliseconds(200), leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in
            self?.pollVialUnlockOnce()
        }
        unlockPollTimer = timer
        timer.resume()
    }

    private func stopUnlockPolling() {
        unlockPollTimer?.cancel()
        unlockPollTimer = nil
    }

    private func pollVialUnlockOnce() {
        guard !isPaused, !isStopped, activeDevice != nil, isVialDevice, vialUnlockInProgress else {
            stopUnlockPolling()
            return
        }

        // CMD_VIAL_UNLOCK_POLL (0xFE, 0x07) -> [unlocked(0|1), in_progress(0|1), counter(0..50)]
        guard let resp = sendReceive([0xFE, 0x07], timeoutMs: 180),
              resp.count >= 3,
              resp[0] <= 1,
              resp[1] <= 1 else {
            // Ignore malformed or timed-out packets without resetting state
            return
        }

        let unlocked = (resp[0] == 1)
        let inProgress = (resp[1] == 1)
        let counter = Int(resp[2])

        if unlocked {
            stopUnlockPolling()
            vialUnlockInProgress = false
            isVialLocked = false
            emitVialUnlockState(.unlocked)
            startPolling()
            return
        }

        if counter > vialUnlockCounterMax {
            vialUnlockCounterMax = counter
        }

        if !inProgress {
            // Firmware exited unlock mode on its own without unlocking
            stopUnlockPolling()
            vialUnlockInProgress = false
            isVialLocked = true
            emitVialUnlockState(VialUnlockState(
                isLocked: true,
                isUnlocking: false,
                countdown: 0,
                unlockKeys: vialUnlockKeys
            ))
            return
        }

        emitVialUnlockState(VialUnlockState(
            isLocked: true,
            isUnlocking: true,
            countdown: counter,
            unlockKeys: vialUnlockKeys
        ))
    }

    // MARK: - Live Switch Matrix Polling (60 Hz)

    private func startPolling() {
        stopPolling()
        let timer = DispatchSource.makeTimerSource(queue: hidQueue)
        timer.schedule(deadline: .now() + .milliseconds(20), repeating: .milliseconds(16), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            self?.pollMatrixOnce()
        }
        pollTimer = timer
        timer.resume()
    }

    private func stopPolling() {
        pollTimer?.cancel()
        pollTimer = nil
    }

    private func pollMatrixOnce() {
        guard !isPaused, !isStopped, activeDevice != nil, !isVialLocked, !vialUnlockInProgress else { return }

        // VIA id_get_keyboard_value (0x02) -> id_switch_matrix_state (0x03)
        guard let resp = sendReceive([0x02, 0x03], timeoutMs: 45),
              resp.count >= 2 + activeRows,
              resp[0] == 0x02,
              resp[1] == 0x03 else {
            return
        }

        let bytesPerRow = max(1, (activeCols + 7) / 8)
        guard resp.count >= 2 + activeRows * bytesPerRow else { return }

        var pressed = Set<MatrixPos>()
        var idx = 2
        for row in 0..<activeRows {
            // QMK via.c packs multi-byte matrix_row_t big-endian (MSB first), 1-byte rows directly
            var rowMask: UInt32 = 0
            for _ in 0..<bytesPerRow {
                rowMask = (rowMask << 8) | UInt32(resp[idx])
                idx += 1
            }
            if rowMask != 0 {
                for col in 0..<activeCols {
                    if (rowMask & (1 << col)) != 0 {
                        pressed.insert(MatrixPos(row: row, col: col))
                    }
                }
            }
        }

        if pressed != lastPressed {
            lastPressed = pressed
            DispatchQueue.main.async { [weak self] in
                self?.onMatrixUpdate?(pressed)
            }
        }
    }

    // MARK: - Device Metadata Helpers

    private func deviceName(_ device: IOHIDDevice) -> String {
        if let prop = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String, !prop.isEmpty {
            return prop
        }
        return "QMK Keyboard"
    }

    private func deviceIntProperty(_ device: IOHIDDevice, key: String) -> Int? {
        IOHIDDeviceGetProperty(device, key as CFString) as? Int
    }

    private func emitStatus(_ status: HIDConnectionStatus) {
        DispatchQueue.main.async { [weak self] in
            self?.onStatusChange?(status)
        }
    }
}
