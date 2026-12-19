import AppKit

typealias ID = CGDirectDisplayID

enum Strategy: String, CaseIterable {
    case main, secondary, automatic

    var title: String {
        switch self {
        case .main: "优先主屏幕"
        case .secondary: "优先副屏幕"
        case .automatic: "系统自动"
        }
    }

    func target(main: ID, secondary: ID) -> ID? {
        switch self {
        case .main: main
        case .secondary: secondary
        case .automatic: nil
        }
    }
}

struct Resolution: Equatable {
    let width, height, pixelsWide, pixelsHigh: Int
    init(_ mode: CGDisplayMode) {
        width = mode.width
        height = mode.height
        pixelsWide = mode.pixelWidth
        pixelsHigh = mode.pixelHeight
    }
}

struct SavedScreen {
    let mode: CGDisplayMode
    let origin: CGPoint

    init?(_ id: ID) {
        guard let current = CGDisplayCopyDisplayMode(id) else { return nil }
        mode = current
        origin = CGDisplayBounds(id).origin
    }
}

struct Panel: Identifiable, Equatable {
    let id: ID
    let name: String
    let source: ID
    let fixed: Bool
    let asleep: Bool
    let resolution: Resolution?
    let size: String
}

struct Issue: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Layout: Equatable {
    var panels: [Panel]
    var main: ID { panels.first?.id ?? 0 }

    func restriction(_ p: Panel) -> String? {
        if p.id == main || main == 0 || !panels.contains(p) { return "显示器已变更，请刷新。" }
        if p.fixed { return "此设备要求保持镜像。" }
        if p.asleep || panels[0].asleep { return "请先唤醒显示器。" }
        if panels.contains(where: { $0.source == p.id }) { return "此屏是其他屏幕的镜像源，请先解除关联。" }
        return nil
    }

    func configure(_ p: Panel, mirror: Bool, modes: [ID: SavedScreen],
                   preview: Bool = false) throws {
        if let reason = restriction(p) { throw Issue(reason) }
        let source = mirror ? main : kCGNullDirectDisplay
        if p.source == source { return }
        func check(_ result: CGError) throws {
            if result != .success { throw Issue("macOS 无法配置显示器（错误 \(result.rawValue)）。请检查显示器设置。") }
        }
        var ref: CGDisplayConfigRef?
        try check(CGBeginDisplayConfiguration(&ref))
        guard let ref else { throw Issue("无法创建显示配置。") }
        do {
            try check(CGConfigureDisplayMirrorOfDisplay(ref, p.id, source))
            for id in [main, p.id] {
                guard let saved = modes[id] else { continue }
                try check(CGConfigureDisplayWithDisplayMode(ref, id, saved.mode, nil))
                if !mirror && id == p.id {
                    try check(CGConfigureDisplayOrigin(ref, id, Int32(saved.origin.x), Int32(saved.origin.y)))
                }
            }
        } catch {
            try check(CGCancelDisplayConfiguration(ref))
            throw error
        }
        if preview {
            try check(CGCancelDisplayConfiguration(ref))
            return
        }
        try check(CGCompleteDisplayConfiguration(ref, .permanently))
    }
}

@MainActor
final class Displays: NSObject, ObservableObject {
    @Published var layout = Layout(panels: [])
    @Published var message: String?
    @Published var busy = false
    @Published var strategy = Strategy(rawValue: UserDefaults.standard.string(forKey: "strategy") ?? "") ?? .main {
        didSet { UserDefaults.standard.set(strategy.rawValue, forKey: "strategy") }
    }
    let lighting = Lighting()
    @Published var disconnect: Panel?
    @Published var offline = [ID]()
    private var saved = [ID: SavedScreen]()
    private var names = [String:String]()

    func offlineName(_ id: ID) -> String {
        let name = names[Hardware.key(id)] ?? "显示器 \(id)"
        let duplicate = layout.panels.contains { names[Hardware.key($0.id)] == name } ||
            offline.contains { $0 != id && names[Hardware.key($0)] == name }
        return duplicate ? "\(name) · \(id)" : name
    }

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        refresh()
    }

    func read() throws -> Layout {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { throw Issue("未检测到在线显示器。") }
        var ids = [ID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { throw Issue("读取失败，请刷新。") }
        ids = Array(ids.prefix(Int(count)))
        let main = CGMainDisplayID()
        guard let index = ids.firstIndex(of: main) else { throw Issue("主屏幕已变更，请刷新。") }
        ids.swapAt(0, index)
        var activeNames = [ID:String]()
        for screen in NSScreen.screens {
            if let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                activeNames[n.uint32Value] = Hardware.nonempty(screen.localizedName)
            }
        }
        for id in Set(ids + Hardware.connected()) {
            let key = Hardware.key(id)
            if let name = activeNames[id] ?? Hardware.name(id) {
                names[key] = name
            }
        }
        return Layout(panels: ids.map { id in
            let name = names[Hardware.key(id)] ?? (CGDisplayIsBuiltin(id) != 0 ? "内建显示器" : "显示器 \(id)")
            let duplicate = ids.contains { $0 != id && names[Hardware.key($0)] == name }
            let bounds = CGDisplayBounds(id)
            return Panel(id: id, name: duplicate ? "\(name) · \(id)" : name,
                         source: CGDisplayMirrorsDisplay(id), fixed: CGDisplayIsAlwaysInMirrorSet(id) != 0,
                         asleep: CGDisplayIsAsleep(id) != 0,
                         resolution: CGDisplayCopyDisplayMode(id).map(Resolution.init),
                         size: bounds.width > 0 ? "\(Int(bounds.width)) × \(Int(bounds.height))" : "")
        })
    }

    func update(_ current: Layout) {
        if layout.main != current.main || Set(layout.panels.map(\.id)) != Set(current.panels.map(\.id)) {
            saved.removeAll()
        }
        layout = current
        offline = Hardware.connected().filter {
            $0 != 0 && CGDisplayIsBuiltin($0) == 0 && CGDisplayIsOnline($0) == 0 &&
            !current.panels.map(\.id).contains($0)
        }
        lighting.reload(current)
        if !busy {
            for panel in current.panels.dropFirst() where panel.source != current.main {
                saved[panel.id] = nil
            }
            if !current.panels.contains(where: { $0.source == current.main }) { saved.removeAll() }
        }
    }

    @objc func refresh() {
        do { update(try read()) }
        catch { layout = Layout(panels: []); message = error.localizedDescription }
    }

    func toggle(_ id: ID, on: Bool) {
        guard !busy else { return }
        do {
            let current = try read()
            guard layout == current, on ? offline.contains(id) : current.panels.contains(where: { $0.id == id }) else {
                update(current)
                throw Issue("显示器已变更，请重新选择。")
            }
            busy = true
            message = nil
            try Hardware.connection(id, on: on, layout: current)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
                busy = false
                refresh()
                if (CGDisplayIsOnline(id) != 0) != on {
                    message = "系统尚未完成切换，请刷新或重新连接视频线。"
                }
            }
        } catch {
            busy = false
            message = error.localizedDescription
        }
    }

    func select(_ p: Panel, mirror: Bool) {
        guard !busy else { return }
        do {
            let current = try read()
            guard current == layout else {
                update(current)
                throw Issue("显示配置已更新，请重新选择。")
            }
            busy = true
            message = nil
            let main = current.main
            let otherMirrors = current.panels.contains { $0.id != p.id && $0.source == main }
            var modes = [ID: SavedScreen]()
            var next = saved
            if mirror {
                if !otherMirrors { next[main] = SavedScreen(main) }
                if p.source == 0 { next[p.id] = SavedScreen(p.id) }
                if let target = strategy.target(main: main, secondary: p.id) {
                    guard let preferred = SavedScreen(target) else {
                        throw Issue("无法读取首选屏幕的显示模式，请选择系统自动。")
                    }
                    modes[target] = preferred
                }
            } else if p.source == main {
                modes[p.id] = saved[p.id]
                if !otherMirrors { modes[main] = saved[main] }
            }
            do {
                try current.configure(p, mirror: mirror, modes: modes)
            } catch {
                guard !mirror && !modes.isEmpty else { throw error }
                try current.configure(p, mirror: false, modes: [:])
                message = "无法恢复原显示配置，已请求系统自动扩展。"
            }
            saved = next
            let requested = modes
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [self] in
                busy = false
                refresh()
                guard let panel = layout.panels.first(where: { $0.id == p.id }) else { return }
                if layout.main != main || panel.source != (mirror ? main : 0) {
                    message = "当前配置与选择不一致，请检查系统显示器设置。"
                } else if requested.contains(where: { id, screen in
                    let actual = layout.panels.first { $0.id == id }?.resolution
                    return actual != Resolution(screen.mode) ||
                        (!mirror && CGDisplayBounds(id).origin != screen.origin)
                }) {
                    message = mirror ? "已镜像，macOS 调整了首选屏幕的分辨率。" : "已扩展，macOS 调整了原分辨率或排列位置。"
                }
            }
        } catch {
            busy = false
            message = error.localizedDescription
        }
    }
}
