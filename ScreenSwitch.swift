import SwiftUI

@main
struct ScreenSwitch: App {
    @StateObject private var displays = Displays()
    var body: some Scene {
        MenuBarExtra("屏幕切换", systemImage: "rectangle.on.rectangle") {
            Controls(model: displays)
        }.menuBarExtraStyle(.window)
    }
}

struct Controls: View {
    @ObservedObject var model: Displays
    var layout: Layout { model.layout }
    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("屏幕切换").font(.system(size: 16, weight: .semibold))
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button { model.message = nil; model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(model.busy).help("刷新显示器")
            }
            if let main = layout.panels.first {
                HStack(spacing: 10) {
                    Image(systemName: "display").font(.title2).foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(main.name).fontWeight(.medium).lineLimit(1)
                        Text(main.size).foregroundStyle(.secondary).font(.caption)
                        if let detail = scaling(main) {
                            Text(detail).foregroundStyle(.secondary).font(.caption)
                        }
                    }
                    Spacer()
                    Text("主屏幕").font(.caption.weight(.medium)).foregroundStyle(.blue)
                        .padding(.horizontal, 8).padding(.vertical, 4).background(.blue.opacity(0.10), in: Capsule())
                }
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("镜像分辨率").fontWeight(.medium)
                    Picker("镜像分辨率", selection: $model.strategy) {
                        ForEach(Strategy.allCases, id: \.self) { strategy in
                            Text(strategy.title).tag(strategy)
                        }
                    }.labelsHidden().pickerStyle(.segmented).disabled(model.busy)
                    Text(model.strategy == .automatic
                         ? "下次开启镜像时，由 macOS 选择分辨率。"
                         : "下次开启镜像时，尽量保留所选屏幕的当前分辨率。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if layout.panels.count == 1 {
                    Text("连接另一台显示器后，即可选择镜像或扩展。").foregroundStyle(.secondary).padding(.vertical, 8)
                } else if layout.panels.count > 4 {
                    ScrollView { rows }.frame(height: 330)
                } else { rows }
            }
            if let message = model.message {
                Text(message).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Button("显示器设置…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension")!)
                }
                Spacer()
                Button("退出") { NSApp.terminate(nil) }
            }.foregroundStyle(.secondary)
        }
        .padding(18).frame(width: 340).buttonStyle(.plain)
        .onAppear { model.refresh() }
    }

    func scaling(_ panel: Panel) -> String? {
        guard let r = panel.resolution, r.pixelsWide > r.width else { return nil }
        return "HiDPI · 渲染 \(r.pixelsWide) × \(r.pixelsHigh)"
    }

    var rows: some View {
        VStack(spacing: 12) {
            ForEach(Array(layout.panels.dropFirst())) { p in
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(p.name).fontWeight(.semibold).lineLimit(1)
                        Spacer()
                        Text(p.size).font(.caption).foregroundStyle(.secondary)
                    }
                    if let detail = scaling(p) {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 6) {
                        choice(p, mirror: true)
                        choice(p, mirror: false)
                    }.disabled(model.busy || layout.restriction(p) != nil)
                    if let reason = layout.restriction(p) {
                        Text(reason).font(.caption).foregroundStyle(.secondary)
                    } else if p.source != 0 && p.source != layout.main {
                        Text("正在镜像 " + (layout.panels.first { $0.id == p.source }?.name ?? "其他显示器")).font(.caption)
                    }
                }.padding(12).background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    func choice(_ p: Panel, mirror: Bool) -> some View {
        let selected = p.source == (mirror ? layout.main : 0)
        return Button {
            if !selected { model.select(p, mirror: mirror) }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: mirror ? "rectangle.on.rectangle" : "rectangle.split.2x1")
                Text(mirror ? "镜像主屏幕" : "扩展桌面").font(.system(size: 12, weight: .medium))
            }
            .frame(maxWidth: .infinity).frame(height: 34)
            .foregroundStyle(selected ? Color.white : .primary)
            .background(selected ? Color.blue : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }.accessibilityAddTraits(selected ? .isSelected : [])
    }
}
