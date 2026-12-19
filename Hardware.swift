import AppKit
import IOKit

// Resolve undocumented macOS entry points at runtime. Missing symbols disable their controls.
enum Hardware {
    static func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        guard let pointer = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(pointer, to: type)
    }

    private static let info = symbol("CoreDisplay_DisplayCreateInfoDictionary",
        (@convention(c) (ID) -> Unmanaged<CFDictionary>?).self)

    static func details(_ id: ID) -> NSDictionary? {
        info?(id)?.takeRetainedValue() as NSDictionary?
    }

    static func nonempty(_ value: String?) -> String? {
        guard let name = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        return name
    }

    static func name(_ id: ID) -> String? {
        guard let info = details(id) else { return nil }
        if let names = info["DisplayProductName"] as? [String:String],
           let name = nonempty(names["zh_CN"]) ?? nonempty(names["en_US"]) ?? names.values.compactMap(nonempty).first {
            return name
        }
        // CoreDisplay can return empty names while the framebuffer still has the monitor model.
        guard let path = info["IODisplayLocation"] as? String else { return nil }
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, path)
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        guard let attributes = IORegistryEntryCreateCFProperty(entry, "DisplayAttributes" as CFString, nil, 0)?
                .takeRetainedValue() as? [String:Any],
              let product = attributes["ProductAttributes"] as? [String:Any] else { return nil }
        return nonempty(product["ProductName"] as? String)
    }

    private static let create = symbol("IOAVServiceCreateWithService",
        (@convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?).self)
    typealias Transfer = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> Int32
    private static let write = symbol("IOAVServiceWriteI2C", Transfer.self)
    private static let read = symbol("IOAVServiceReadI2C", Transfer.self)

    // Match dispextN to dcpextN, never rely on the order of the IOKit iterator.
    static func service(_ id: ID) -> CFTypeRef? {
        guard CGDisplayIsOnline(id) != 0, CGDisplayIsBuiltin(id) == 0,
              let path = details(id)?["IODisplayLocation"] as? String,
              let port = path.components(separatedBy: "/").first(where: { $0.hasPrefix("dispext") }),
              let index = Int(port.dropFirst(7).prefix(while: { $0.isNumber })) else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator) == 0 else { return nil }
        defer { IOObjectRelease(iterator) }
        var result: CFTypeRef?
        while true {
            let entry = IOIteratorNext(iterator)
            if entry == 0 { break }
            defer { IOObjectRelease(entry) }
            var buffer = [CChar](repeating: 0, count: 4096)
            guard IORegistryEntryGetPath(entry, kIOServicePlane, &buffer) == 0,
                  String(cString: buffer).contains("/dcpext\(index)@"),
                  IORegistryEntryCreateCFProperty(entry, "Location" as CFString, nil, 0)?.takeRetainedValue() as? String == "External" else { continue }
            guard result == nil else { return nil }
            result = create?(nil, entry)?.takeRetainedValue()
        }
        return result
    }

    static func packet(_ value: UInt16?) -> [UInt8] {
        var bytes: [UInt8] = [0x82, 0x01, 0x10]
        if let value { bytes = [0x84, 0x03, 0x10, UInt8(value >> 8), UInt8(truncatingIfNeeded: value)] }
        return bytes + [bytes.reduce(0x6e ^ 0x51, ^)]
    }

    static func send(_ service: CFTypeRef, _ value: UInt16?) -> Bool {
        var data = packet(value)
        return data.withUnsafeMutableBytes { write?(service, 0x37, 0x51, $0.baseAddress!, UInt32($0.count)) == 0 }
    }

    struct Level {
        let value, maximum: UInt16
        var percent: Double { (100 * Double(value) / Double(maximum)).rounded() }
    }

    static func parse(_ bytes: [UInt8]) -> Level? {
        guard bytes.count == 11, bytes.starts(with: [0x6e,0x88,0x02,0,0x10]),
              bytes.reduce(0x50, ^) == 0 else { return nil }
        let max = UInt16(bytes[6]) << 8 | UInt16(bytes[7])
        let value = UInt16(bytes[8]) << 8 | UInt16(bytes[9])
        return max > 0 && value <= max ? Level(value: value, maximum: max) : nil
    }

    static func brightness(_ service: CFTypeRef) -> Level? {
        for _ in 0..<3 {
            guard send(service, nil) else { return nil }
            Thread.sleep(forTimeInterval: 0.05)
            var bytes = [UInt8](repeating: 0, count: 11)
            if read?(service, 0x37, 0, &bytes, 11) == 0, let level = parse(bytes) { return level }
        }
        return nil
    }
}

extension Hardware {
    static let enable = symbol("CGSConfigureDisplayEnabled",
        (@convention(c) (CGDisplayConfigRef, ID, Int32) -> Int32).self)
    private static let list = symbol("CGSGetDisplayList",
        (@convention(c) (UInt32, UnsafeMutablePointer<ID>, UnsafeMutablePointer<UInt32>) -> Int32).self)

    static func connected() -> [ID] {
        var ids = [ID](repeating: 0, count: 64)
        var count: UInt32 = 0
        guard list?(64, &ids, &count) == 0, count <= 64 else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    static func key(_ id: ID) -> String {
        "\(id)-\(CGDisplayVendorNumber(id))-\(CGDisplayModelNumber(id))-\(CGDisplaySerialNumber(id))"
    }

    static func canDisconnect(_ id: ID, in layout: Layout) -> Bool {
        guard enable != nil, connected().contains(id), CGDisplayIsBuiltin(id) == 0,
              let panel = layout.panels.first(where: { $0.id == id }), !panel.fixed, !panel.asleep,
              !layout.panels.contains(where: { $0.source == id }) else { return false }
        return layout.panels.contains {
            $0.id != id && !$0.asleep && $0.source == 0 && CGDisplayIsActive($0.id) != 0
        }
    }

    static func connection(_ id: ID, on: Bool, layout: Layout, preview: Bool = false) throws {
        guard let enable, connected().contains(id), CGDisplayIsBuiltin(id) == 0,
              on ? CGDisplayIsOnline(id) == 0 : canDisconnect(id, in: layout) else {
            throw Issue("请保留一块独立且可用的屏幕，并确认显示器仍然连接。")
        }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { throw Issue("无法创建显示配置。") }
        if !on && CGDisplayMirrorsDisplay(id) != 0 &&
            CGConfigureDisplayMirrorOfDisplay(config, id, 0) != .success {
            CGCancelDisplayConfiguration(config)
            throw Issue("请先切回扩展桌面。")
        }
        let code = enable(config, id, on ? 1 : 0)
        if code != 0 || preview {
            CGCancelDisplayConfiguration(config)
            if code != 0 { throw Issue("系统拒绝切换连接（\(code)）。") }
            return
        }
        guard CGCompleteDisplayConfiguration(config, .forSession) == .success else {
            throw Issue("无法切换连接，请检查系统显示器设置。")
        }
    }
}

// One worker per display. While a transfer is in flight only the newest target matters.
@MainActor
final class BrightnessChannel {
    private let maximum: UInt16
    private let write: (UInt16) async -> Bool
    private let read: () async -> Hardware.Level?
    private let report: (Hardware.Level?, Bool) -> Void
    private var target: UInt16
    private var lastSent: UInt16?
    private var revision = 0
    private var worker: Task<Void, Never>?

    init(initial: Hardware.Level, write: @escaping (UInt16) async -> Bool,
         read: @escaping () async -> Hardware.Level?,
         report: @escaping (Hardware.Level?, Bool) -> Void) {
        maximum = initial.maximum
        target = initial.value
        lastSent = initial.value
        self.write = write
        self.read = read
        self.report = report
    }

    var active: Bool { worker != nil }
    func cancel() { worker?.cancel() }

    func request(_ percent: Double) {
        let value = UInt16((min(100, max(0, percent)) * Double(maximum) / 100).rounded())
        if target == value && active { return }
        target = value
        revision += 1
        if !active { worker = Task { await self.run() } }
    }

    private func run() async {
        defer { worker = nil }
        while !Task.isCancelled {
            let value = target
            let version = revision
            if value != lastSent {
                lastSent = await write(value) ? value : nil
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
            guard !Task.isCancelled else { return }
            if version != revision { continue }
            // A new drag during settling supersedes this readback.
            for _ in 0..<5 where revision == version && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000)
            }
            guard !Task.isCancelled else { return }
            if version != revision { continue }
            let actual = await read()
            guard !Task.isCancelled else { return }
            lastSent = actual?.value
            if version != revision { continue }
            report(actual, actual?.value == value)
            return
        }
    }
}

@MainActor
final class Lighting: ObservableObject {
    private var channels = [ID: BrightnessChannel]()
    @Published var levels = [ID: Double]()
    @Published var dimming = [ID: Double]()
    @Published var pending = Set<ID>()
    @Published var failure: String?
    private let queue = DispatchQueue(label: "ScreenSwitch.DDC", qos: .userInitiated)
    private var windows = [ID:NSWindow]()
    private var generation = 0
    private var previous = Layout(panels: [])

    func reload(_ layout: Layout) {
        if layout != previous {
            for window in windows.values { window.orderOut(nil) }
            windows.removeAll()
            dimming.removeAll()
            levels.removeAll()
            channels.values.forEach { $0.cancel() }
            channels.removeAll()
            previous = layout
        }
        generation += 1
        let token = generation
        pending = Set(layout.panels.filter { !$0.asleep && channels[$0.id]?.active != true }.map(\.id))
        for id in pending {
            queue.async { [weak self] in
                let key = Hardware.key(id)
                let level = Hardware.service(id).flatMap(Hardware.brightness)
                DispatchQueue.main.async { [weak self] in
                    guard let self, token == self.generation else { return }
                    self.pending.remove(id)
                    guard self.channels[id]?.active != true else { return }
                    self.levels[id] = level?.percent
                    self.channels[id] = level.map { self.channel(id, key: key, initial: $0) }
                }
            }
        }
    }

    private func channel(_ id: ID, key: String, initial: Hardware.Level) -> BrightnessChannel {
        let queue = self.queue
        return BrightnessChannel(initial: initial, write: { raw in
            await withCheckedContinuation { continuation in
                queue.async {
                    guard Hardware.key(id) == key, let service = Hardware.service(id) else {
                        continuation.resume(returning: false)
                        return
                    }
                    continuation.resume(returning: Hardware.send(service, raw))
                }
            }
        }, read: {
            await withCheckedContinuation { continuation in
                queue.async {
                    continuation.resume(returning: Hardware.key(id) == key
                        ? Hardware.service(id).flatMap(Hardware.brightness) : nil)
                }
            }
        }, report: { [weak self] actual, matched in
            guard let self else { return }
            if let actual { self.levels[id] = actual.percent }
            if !matched { self.failure = "未能确认目标亮度，请检查显示器的 DDC/CI 设置并刷新。" }
        })
    }

    func set(_ id: ID, percent: Double) {
        guard let channel = channels[id] else { return }
        if failure != nil { failure = nil }
        levels[id] = percent
        channel.request(percent)
    }

    func dim(_ id: ID, to percent: Double) {
        if percent >= 100 {
            windows.removeValue(forKey: id)?.orderOut(nil)
            dimming[id] = 100
            return
        }
        let alpha = min(0.85, max(0, 1 - percent / 100))
        if let window = windows[id] {
            window.alphaValue = alpha
            dimming[id] = percent
            return
        }
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }) else { return }
        dimming[id] = percent
        let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.setFrame(screen.frame, display: false)
        window.backgroundColor = .black
        window.isOpaque = false
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        window.alphaValue = alpha
        window.orderFrontRegardless()
        windows[id] = window
    }
}
