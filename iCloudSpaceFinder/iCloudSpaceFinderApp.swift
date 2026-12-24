import SwiftUI

@main
struct iCloudSpaceFinderApp: App {
    var body: some Scene {
        WindowGroup("iCloud Space Finder") {
            ContentView()
        }
        .defaultSize(width: 1120, height: 700)
        .windowResizability(.contentMinSize)
        .commands {
            // Single-window utility: no "New Window" item.
            CommandGroup(replacing: .newItem) {}
        }
    }
}
