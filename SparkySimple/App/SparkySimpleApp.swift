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
            #if DEBUG
                .preferredColorScheme(
                    ProcessInfo.processInfo.environment["SPARKY_DARK"] == nil ? nil : .dark)
            #endif
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model.restore()
            case .background: CoachNotifier.scheduleNextCheck(soon: model.session?.chat.isBusy == true)
            default: break
            }
        }
        .backgroundTask(.appRefresh(CoachNotifier.taskID)) {
            await CoachNotifier.check()
            await model.session?.lookForAnswer()
        }
    }
}
