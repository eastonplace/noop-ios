import SwiftUI

/// This standalone runner does not relink or replace either release under test.
@main
struct LabHost: App {
    var body: some Scene {
        WindowGroup { Text("NOOP measurement host") }
    }
}
