import SwiftUI

/// Original and result side by side, changed words highlighted.
struct CompareView: View {
    let document: TextDocument

    var body: some View {
        let blocks = document.blocks.filter(\.rewritable)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 16) {
                    HStack {
                        Text(L("text.view.original"))
                        Spacer()
                        CopyTextButton(title: L("text.copy")) { document.copyText(rewritten: false) }
                    }
                    .frame(maxWidth: .infinity)
                    HStack {
                        Text(L("text.view.result"))
                        Spacer()
                        CopyTextButton(title: L("text.copy")) { document.copyText(rewritten: true) }
                    }
                    .frame(maxWidth: .infinity)
                }
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
                ForEach(blocks) { block in
                    CompareRow(block: block)
                    ThemeDivider().opacity(0.5)
                }
            }
            .padding(Theme.padding)
            .textSelection(.enabled)
        }
    }
}

private struct CompareRow: View {
    let block: TextBlock

    var body: some View {
        if let rewritten = block.plainRewritten {
            let (left, right, _) = WordDiff.compare(block.plainText, rewritten)
            HStack(alignment: .top, spacing: 16) {
                Text(left).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(right).font(.system(size: 12))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            HStack(alignment: .top, spacing: 16) {
                Text(block.plainText).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(block.failed ? L("rewrite.block.failed") : L("compare.pending"))
                    .font(.system(size: 12)).foregroundStyle(block.failed ? Theme.warning : Theme.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// "AI signs" summary for the original and the result. A guide, not a detector.
struct AISignsCard: View {
    @Environment(AppModel.self) private var model
    let document: TextDocument
    @Binding var highlight: Bool

    var body: some View {
        if let original = model.text.signsOriginal {
            content(original, model.text.signsResult)
        }
    }

    private func content(_ original: AISignsReport, _ result: AISignsReport?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionCaption(text: L("signs.title"))
                Spacer()
                Toggle(L("signs.highlight"), isOn: $highlight)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow {
                    Text("")
                    Text(L("text.view.original")).foregroundStyle(Theme.textTertiary)
                    if result != nil { Text(L("text.view.result")).foregroundStyle(Theme.textTertiary) }
                }
                row(L("signs.stoplist"), original.totalStoplistHits, result?.totalStoplistHits)
                row(L("signs.dashes"), original.dashCount, result?.dashCount)
                GridRow {
                    Text(L("signs.variation"))
                    variation(original)
                    if let result { variation(result) }
                }
                GridRow {
                    Text(L("signs.starts"))
                    starts(original)
                    if let result { starts(result) }
                }
            }
            .font(.system(size: 11))
            Text(L("signs.disclaimer"))
                .font(.system(size: 10))
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(12)
        .panelBackground(Theme.panelRaised)
    }

    private func row(_ title: String, _ a: Int, _ b: Int?) -> some View {
        GridRow {
            Text(title)
            Text("\(a)").foregroundStyle(a > 0 ? Theme.warning : Theme.success)
            if let b { Text("\(b)").foregroundStyle(b > 0 ? Theme.warning : Theme.success) }
        }
    }

    private func variation(_ report: AISignsReport) -> some View {
        Text(String(format: "%.2f", report.lengthVariation) + (report.isMonotonous ? " ⚠︎" : ""))
            .foregroundStyle(report.isMonotonous ? Theme.warning : Theme.success)
            .help(L("signs.variation.help"))
    }

    private func starts(_ report: AISignsReport) -> some View {
        Text(report.repeatedStarts.isEmpty ? "—" : report.repeatedStarts.prefix(2).map { "«\($0.phrase)» ×\($0.count)" }.joined(separator: ", "))
            .foregroundStyle(report.repeatedStarts.isEmpty ? Theme.success : Theme.warning)
            .lineLimit(1)
    }
}
