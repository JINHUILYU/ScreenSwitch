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
            try state.configure(p, mirror: p.source != state.main, preview: true)
            let after = try d.read()
            precondition(after == state)
            print("Staged and cancelled:", p.name)
        }
    }
}
