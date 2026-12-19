import AppKit

typealias ID = CGDirectDisplayID

struct Panel: Identifiable, Equatable {
    let id: ID
    let name: String
    let source: ID
    let fixed: Bool
    let asleep: Bool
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

    func configure(_ p: Panel, mirror: Bool, preview: Bool = false) throws {
        if let reason = restriction(p) { throw Issue(reason) }
        let source = mirror ? main : kCGNullDirectDisplay
        if p.source == source { return }
        func check(_ result: CGError) throws {
            if result != .success { throw Issue("macOS 无法配置显示器（错误 \(result.rawValue)）。请检查显示器设置。") }
        }
        var ref: CGDisplayConfigRef?
        try check(CGBeginDisplayConfiguration(&ref))
        guard let ref else { throw Issue("无法创建显示配置。") }
        let result = CGConfigureDisplayMirrorOfDisplay(ref, p.id, source)
        if preview || result != .success {
            try check(CGCancelDisplayConfiguration(ref))
            try check(result)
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
    private var names = [ID:String]()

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
        names = names.filter { ids.contains($0.key) }
        for screen in NSScreen.screens {
            if let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                names[n.uint32Value] = screen.localizedName
            }
        }
        return Layout(panels: ids.map { id in
            let name = names[id] ?? (CGDisplayIsBuiltin(id) != 0 ? "内建显示器" : "显示器 \(id)")
            let duplicate = ids.contains { $0 != id && names[$0] == name }
            let bounds = CGDisplayBounds(id)
            return Panel(id: id, name: duplicate ? "\(name) · \(id)" : name,
                         source: CGDisplayMirrorsDisplay(id), fixed: CGDisplayIsAlwaysInMirrorSet(id) != 0,
                         asleep: CGDisplayIsAsleep(id) != 0,
                         size: bounds.width > 0 ? "\(Int(bounds.width)) × \(Int(bounds.height))" : "")
        })
    }

    @objc func refresh() {
        do { layout = try read(); if !busy { message = nil } }
        catch { layout = Layout(panels: []); message = error.localizedDescription }
    }

    func select(_ p: Panel, mirror: Bool) {
        guard !busy else { return }
        do {
            let current = try read()
            guard current == layout else {
                layout = current
                throw Issue("显示配置已更新，请重新选择。")
            }
            busy = true
            message = nil
            try current.configure(p, mirror: mirror)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [self] in
                busy = false
                refresh()
                guard let panel = layout.panels.first(where: { $0.id == p.id }) else { return }
                if layout.main != current.main || panel.source != (mirror ? current.main : 0) {
                    message = "当前配置与选择不一致，请检查系统显示器设置。"
                }
            }
        } catch {
            busy = false
            message = error.localizedDescription
        }
    }
}
