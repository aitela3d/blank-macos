import Foundation
import Observation

enum SidebarTab: String, CaseIterable, Identifiable {
    case media
    case text
    case history
    case settings

    var id: String { rawValue }

    var titleKey: String { "tab.\(rawValue)" }

    var systemImage: String {
        switch self {
        case .media: "photo.on.rectangle.angled"
        case .text: "text.alignleft"
        case .history: "clock.arrow.circlepath"
        case .settings: "gearshape"
        }
    }
}

/// Root state of the app. Owns the per-tab view models so their state survives tab switches.
@MainActor
@Observable
final class AppModel {
    var tab: SidebarTab = .media
    let settings: SettingsStore
    let tools: ToolsModel
    let media: MediaViewModel
    let text: TextViewModel
    let openRouter: OpenRouterModel
    let history: HistoryStore

    init(settings: SettingsStore = SettingsStore(), tools: ToolsModel = ToolsModel()) {
        self.settings = settings
        self.tools = tools
        media = MediaViewModel(tools: tools, settings: settings)
        let openRouter = OpenRouterModel(settings: settings)
        self.openRouter = openRouter
        text = TextViewModel(settings: settings, openRouter: openRouter)
        let history = HistoryStore()
        self.history = history
        text.onCompleted = { job in history.add(job) }
        text.restoreUnfinished()
        JobStore.cleanup(keeping: Set([text.job?.id].compactMap { $0 }))
        // Launch self-check in an independent task: it must not be cancelled by view updates.
        Task { [tools] in await tools.runCheck() }
    }
}
