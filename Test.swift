import AppKit
@main struct Test {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        let d = Displays()
        let state = try d.read()
        print(state)
        guard let main = state.panels.first else { fatalError() }
        precondition(state.restriction(main) != nil)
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
