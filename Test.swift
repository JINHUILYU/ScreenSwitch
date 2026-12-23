import AppKit
@main struct Test {
    @MainActor static func testSlider() async throws {
        var writes = [UInt16]()
        var reports = [Double]()
        var reads = 0
        let channel = BrightnessChannel(initial: .init(value: 10, maximum: 200), write: { raw in
            writes.append(raw)
            try? await Task.sleep(nanoseconds: 8_000_000)
            return true
        }, read: {
            reads += 1
            let value = writes.last!
            try? await Task.sleep(nanoseconds: 60_000_000)
            return .init(value: value, maximum: 200)
        }, report: { result, matched in
            precondition(matched)
            reports.append(result!.percent)
        })
        for i in 1...160 {
            channel.request(Double(i) / 2)
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        for _ in 0..<200 where reads == 0 { try await Task.sleep(nanoseconds: 5_000_000) }
        precondition(reads == 1 && writes.last == 160 && writes.count < 80)
        // Change direction while the old result is still in flight.
        channel.request(23)
        for _ in 0..<200 where channel.active { try await Task.sleep(nanoseconds: 5_000_000) }
        precondition(!channel.active && writes.last == 46 && reports == [23])
        print("Slider: 161 requests, \(writes.count) writes, stale read ignored, final 23%")
        channel.request(99)
        channel.cancel()
        try await Task.sleep(nanoseconds: 10_000_000)
        precondition(writes.last == 46)
    }

    @MainActor static func main() async throws {
        try await testSlider()
        _ = NSApplication.shared
        precondition(Hardware.packet(nil) == [0x82, 1, 0x10, 0xac])
        precondition(Hardware.packet(50) == [0x84, 3, 0x10, 0, 50, 0x9a])
        var reply: [UInt8] = [0x6e, 0x88, 2, 0, 0x10, 0, 0, 100, 0, 14, 0xce]
        precondition(Hardware.parse(reply)?.percent == 14)
        reply[9] = 15
        precondition(Hardware.parse(reply) == nil && Hardware.parse([]) == nil)
        precondition(Hardware.nonempty("  \n") == nil)
        precondition(Hardware.nonempty("  Display  ") == "Display")
        precondition(Updater.isNewer(remote: "v1.3.0", than: "1.2.1"))
        precondition(Updater.isNewer(remote: "1.10.0", than: "1.3.9"))
        precondition(!Updater.isNewer(remote: "v1.3.0", than: "1.3.0"))
        precondition(!Updater.isNewer(remote: "1.2.2", than: "1.3.0"))
        let sampleSums = """
        0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef  ScreenSwitch-v1.3.0-macOS-universal.zip
        """
        precondition(Updater.parseSHA256(from: sampleSums, fileName: "ScreenSwitch-v1.3.0-macOS-universal.zip") == "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef")
        precondition(Updater.parseSHA256(from: sampleSums, fileName: "Other.zip") == nil)
        let d = Displays()
        for id in d.offline {
            let label = d.offlineName(id)
            precondition(!label.isEmpty)
            d.refresh()
            precondition(d.offlineName(id) == label)
            print("Offline:", label)
        }
        let state = try d.read()
        print(state)
        guard let main = state.panels.first else { fatalError() }
        precondition(state.restriction(main) != nil)
        precondition(!Hardware.canDisconnect(main.id, in: Layout(panels: [main])))
        for p in state.panels where Hardware.canDisconnect(p.id, in: state) {
            try Hardware.connection(p.id, on: false, layout: state, preview: true)
            let unchanged = try d.read()
            precondition(unchanged == state)
            print("Disconnect staged and cancelled:", p.name)
        }
        for p in state.panels.dropFirst() where state.restriction(p) == nil {
            for strategy in Strategy.allCases {
                var modes = [ID: SavedScreen]()
                let target = strategy.target(main: state.main, secondary: p.id)
                switch strategy {
                case .main: precondition(target == state.main)
                case .secondary: precondition(target == p.id)
                case .automatic: precondition(target == nil)
                }
                if let target {
                    modes[target] = SavedScreen(target)!
                }
                try state.configure(p, mirror: p.source != state.main, modes: modes, preview: true)
                print(strategy.title, "OK")
            }
            let after = try d.read()
            precondition(after == state)
            print("Staged and cancelled:", p.name)
        }
    }
}
