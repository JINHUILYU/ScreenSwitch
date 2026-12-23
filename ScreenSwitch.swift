import SwiftUI

@main
struct ScreenSwitch: App {
    @StateObject private var displays = Displays()
    @StateObject private var updater = Updater()
    var body: some Scene {
        MenuBarExtra("屏幕切换", systemImage: "rectangle.on.rectangle") {
            Controls(model: displays, updater: updater)
        }.menuBarExtraStyle(.window)
    }
}

struct Controls: View {
    @ObservedObject var model: Displays
    @ObservedObject var updater: Updater
    var layout: Layout { model.layout }
    var body: some View {
        VStack(spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("屏幕切换").font(.system(size: 16, weight: .semibold))
                Text("v\(updater.currentVersion)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button { model.message = nil; model.lighting.failure = nil; model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(model.busy).help("刷新显示器")
            }
            UpdateBanner(updater: updater)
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
                LightRow(lighting: model.lighting, panel: main, layout: layout)
                if Hardware.canDisconnect(main.id, in: layout) {
                    disconnectButton(main)
                }
                Divider()
                if layout.panels.count > 1 {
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
                }
                if layout.panels.count == 1 && model.offline.isEmpty {
                    Text("连接另一台显示器后，即可选择镜像或扩展。").foregroundStyle(.secondary).padding(.vertical, 8)
                } else if layout.panels.count > 3 {
                    ScrollView { rows }.frame(height: 330)
                } else { rows }
            }
            ForEach(model.offline, id: \.self) { id in
                HStack {
                    Image(systemName: "power").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.offlineName(id)).fontWeight(.medium).lineLimit(2)
                        Text("已断开").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("启用显示器") { model.toggle(id, on: true) }.fixedSize()
                        .foregroundStyle(.blue).disabled(model.busy)
                }.padding(10).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            }
            LightingStatus(lighting: model.lighting)
            if let message = model.message {
                Text(message).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Button("显示器设置…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension")!)
                }
                Spacer()
                ResetDimming(lighting: model.lighting)
                if lightingHasActiveDimming { Spacer() }
                Button("检查更新") { updater.check(manual: true) }
                Spacer()
                Button("退出") { NSApp.terminate(nil) }
            }.foregroundStyle(.secondary)
        }
        .padding(18).frame(width: 370).buttonStyle(.plain)
        .onAppear {
            updater.onBeforeTerminate = {
                for id in Array(model.lighting.dimming.keys) { model.lighting.dim(id, to: 100) }
            }
            model.refresh()
            updater.checkIfNeeded()
        }
        .alert("断开显示器？", isPresented: Binding(get: { model.disconnect != nil }, set: { if !$0 { model.disconnect = nil } }), presenting: model.disconnect) { panel in
            Button("取消", role: .cancel) {}
            Button("断开", role: .destructive) { model.toggle(panel.id, on: false) }
        } message: { panel in
            Text("macOS 将停止向 \(panel.name) 输出画面，窗口可能移动。可在此面板重新启用。")
        }
    }

    var lightingHasActiveDimming: Bool {
        model.lighting.dimming.values.contains { $0 < 100 }
    }

    func disconnectButton(_ panel: Panel) -> some View {
        Button { model.disconnect = panel } label: {
            Label("断开", systemImage: "power").font(.caption)
        }.foregroundStyle(.secondary).disabled(model.busy)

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
                        if Hardware.canDisconnect(p.id, in: layout) { disconnectButton(p) }
                    }
                    if let detail = scaling(p) {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                    LightRow(lighting: model.lighting, panel: p, layout: layout)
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

struct ResetDimming: View {
    @ObservedObject var lighting: Lighting
    var body: some View {
        if lighting.dimming.values.contains(where: { $0 < 100 }) {
            Button("取消全部软件调暗") {
                for id in Array(lighting.dimming.keys) { lighting.dim(id, to: 100) }
            }.foregroundStyle(.blue)
        }
    }
}

struct LightingStatus: View {
    @ObservedObject var lighting: Lighting
    var body: some View {
        if let failure = lighting.failure {
            Text(failure).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct LightRow: View {
    @ObservedObject var lighting: Lighting
    let panel: Panel
    let layout: Layout

    var body: some View {
        let id = panel.id
        let source = panel.source == 0 ? id : panel.source
        let shared = layout.panels.contains { $0.source == source }
        let level = lighting.levels[id]
        let loading = lighting.pending.contains(id)
        let current = level ?? lighting.dimming[source] ?? 100
        let title = level != nil ? "硬件亮度" : (shared ? "镜像组调暗" : "软件调暗")
        if panel.asleep {
            Text("显示器休眠中").font(.caption)
        } else if loading && level == nil {
            HStack {
                ProgressView().controlSize(.small)
                Text("读取亮度…").font(.caption)
                Spacer()
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: "sun.max.fill").foregroundStyle(.orange)
                    Text(title).font(.caption)
                    Slider(value: Binding(get: { current }, set: { value in
                        if level != nil { lighting.set(id, percent: value) }
                        else { lighting.dim(source, to: value) }
                    }), in: (level == nil ? 15.0 : 0.0)...100)
                    .controlSize(.small).accessibilityLabel(title)
                    Text("\(Int(current.rounded()))%").monospacedDigit().font(.caption).frame(width: 38, alignment: .trailing)
                }
                if level == nil {
                    Text(shared ? "未读到硬件亮度。调暗会影响整组屏幕，100% 取消调暗。" : "仅调整画面明暗，100% 取消调暗。")
                        .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

struct UpdateBanner: View {
    @ObservedObject var updater: Updater

    var body: some View {
        switch updater.phase {
        case .idle:
            EmptyView()
        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在检查 GitHub 新版本…").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
        case .upToDate:
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("当前已是最新版本（v\(updater.currentVersion)）").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
        case let .available(rel):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(.blue)
                    Text("发现新版本 \(rel.tag)").font(.caption.weight(.semibold))
                    Spacer()
                    if !rel.notes.isEmpty {
                        Button(updater.expandNotes ? "收起说明" : "更新说明") {
                            updater.expandNotes.toggle()
                        }.font(.caption2).foregroundStyle(.blue)
                    }
                    Button("跳过") { updater.dismiss(skipVersion: true) }
                        .font(.caption2).foregroundStyle(.secondary)
                    Button { updater.dismiss() } label: {
                        Image(systemName: "xmark").font(.caption2)
                    }.foregroundStyle(.secondary).help("暂不提醒")
                }
                if updater.expandNotes, !rel.notes.isEmpty {
                    ScrollView {
                        Text(rel.notes)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }.frame(maxHeight: 96)
                }
                HStack(spacing: 8) {
                    Button {
                        updater.startUpdate(rel)
                    } label: {
                        Text(rel.zipURL != nil ? "立即下载并更新" : "前往发布页下载")
                            .font(.caption.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .foregroundStyle(.white)
                            .background(Color.blue, in: RoundedRectangle(cornerRadius: 7))
                    }
                    Button {
                        NSWorkspace.shared.open(rel.pageURL)
                    } label: {
                        Text("发布页…")
                            .font(.caption)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
            .padding(10)
            .background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        case let .downloading(rel, progress):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(progress != nil ? "正在下载 \(rel.tag)（\(Int((progress! * 100).rounded()))%）…" : "正在连接下载 \(rel.tag)…")
                        .font(.caption)
                    Spacer()
                    Button("取消") { updater.cancelDownload() }
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if let p = progress {
                    ProgressView(value: p).progressViewStyle(.linear)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(10)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        case let .installing(rel):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在校验并安装 \(rel.tag)，即将自动重启…").font(.caption)
                Spacer()
            }
            .padding(10)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        case let .failed(msg, url):
            VStack(alignment: .leading, spacing: 6) {
                Text(msg).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("打开发布页…") { NSWorkspace.shared.open(url) }
                        .font(.caption2).foregroundStyle(.blue)
                    Button("关闭") { updater.dismiss() }
                        .font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                }
            }
            .padding(10)
            .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}
