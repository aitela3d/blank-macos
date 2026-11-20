import SwiftUI

/// Banner shown when the bundled tools failed the launch self-check.
struct ToolsFailureBanner: View {
    let report: SelfCheckReport

    var body: some View {
        ErrorBox(
            title: L("tools.failed.title"),
            message: L("tools.failed.message"),
            details: report.failureDetails
        )
    }
}

/// Self-check results for the About section.
struct ToolsStatusList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch model.tools.state {
            case .checking:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L("tools.checking"))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            case let .finished(report):
                ForEach(report.checks) { check in
                    HStack(spacing: 10) {
                        Image(systemName: check.isOK ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(check.isOK ? Theme.success : Theme.danger)
                        Text(check.tool.rawValue)
                            .font(.system(size: 13))
                        Spacer()
                        Text(check.version ?? L("tools.not.responding"))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(check.isOK ? Theme.textSecondary : Theme.danger)
                            .textSelection(.enabled)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
                HStack {
                    Text(report.allOK ? L("tools.ok") : L("tools.failed.title"))
                        .font(.system(size: 12))
                        .foregroundStyle(report.allOK ? Theme.success : Theme.danger)
                    Spacer()
                    Button(L("tools.recheck")) {
                        Task { await model.tools.runCheck() }
                    }
                    .buttonStyle(SecondaryButtonStyle(compact: true))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
    }
}
