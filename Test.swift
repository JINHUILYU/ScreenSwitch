import AppKit
@main struct Test {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        precondition(Hardware.packet(nil) == [0x82, 1, 0x10, 0xac])
        precondition(Hardware.packet(50) == [0x84, 3, 0x10, 0, 50, 0x9a])
        var reply: [UInt8] = [0x6e, 0x88, 2, 0, 0x10, 0, 0, 100, 0, 14, 0xce]
        precondition(Hardware.parse(reply)?.percent == 14)
        reply[9] = 15
        precondition(Hardware.parse(reply) == nil && Hardware.parse([]) == nil)
        let d = Displays()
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
