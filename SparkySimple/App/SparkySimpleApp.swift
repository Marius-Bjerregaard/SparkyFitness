import SwiftUI

@main
struct SparkySimpleApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            Group {
                if let session = model.session {
                    ChatView(session: session)
                        .id(session.api.account.token)
                } else {
                    LoginView()
                }
            }
            .environment(model)
            .tint(.sparky)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                model.restore()
                Task { await model.session?.refresh() }
            case .background: CoachNotifier.scheduleNextCheck()
            default: break
            }
        }
        .backgroundTask(.appRefresh(CoachNotifier.taskID)) {
            await CoachNotifier.check()
        }
    }
}
