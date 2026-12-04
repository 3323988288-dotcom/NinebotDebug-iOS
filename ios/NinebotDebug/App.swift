import SwiftUI

@main
struct NinebotDebugApp: App {
    @StateObject private var model = VehicleHandshakeModel()

    var body: some Scene {
        WindowGroup {
            VehicleHandshakeView()
                .environmentObject(model)
        }
    }
}
