import SwiftUI

@main
struct A7MonitorApp: App {
    @StateObject private var model = CameraModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            MonitorView(model: model, bluetooth: model.bluetooth)
                .preferredColorScheme(.dark)
                .statusBarHidden()
                .persistentSystemOverlays(.hidden)
        }
        .onChange(of: phase) { phase in
            switch phase {
            case .active:
                UIApplication.shared.isIdleTimerDisabled = true
                model.start()
            case .background:
                UIApplication.shared.isIdleTimerDisabled = false
                model.stop()
            default:
                break
            }
        }
    }
}
