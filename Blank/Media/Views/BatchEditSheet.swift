import SwiftUI

/// Batch edit of capture date, camera, lens, exposure and author for many files.
struct BatchEditSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var dateMode: BatchEdit.DateMode = .none
    @State private var date = Date()
    @State private var shiftHours = 1
    @State private var values: [Field: String] = [:]
    @State private var enabled: Set<Field> = []
    @State private var error: String?

    enum Field: String, CaseIterable, Identifiable {
        case make, model, lens, exposureTime, fNumber, iso, focalLength, author
        var id: String { rawValue }
        var titleKey: String { "batch.field.\(rawValue)" }
        var placeholderKey: String { "batch.placeholder.\(rawValue)" }
    }

    var body: some View {
        let count = model.media.targetItems.count
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("batch.title")).font(.system(size: 17, weight: .semibold))
                Text(L("batch.subtitle", count))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                SectionCaption(text: L("batch.date"))
                Picker("", selection: $dateMode) {
                    Text(L("batch.date.none")).tag(BatchEdit.DateMode.none)
                    Text(L("batch.date.set")).tag(BatchEdit.DateMode.set)
                    Text(L("batch.date.shift")).tag(BatchEdit.DateMode.shift)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                switch dateMode {
                case .none:
                    EmptyView()
                case .set:
                    DatePicker(L("batch.date.value"), selection: $date, displayedComponents: [.date, .hourAndMinute])
                        .datePickerStyle(.field)
                case .shift:
                    HStack(spacing: 8) {
                        Stepper(value: $shiftHours, in: -240...240) {
                            Text(L("batch.shift.hours", shiftHours))
                        }
                        .fixedSize()
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                SectionCaption(text: L("batch.fields"))
                ForEach(Field.allCases) { field in
                    HStack(spacing: 10) {
                        Toggle(isOn: binding(for: field)) {
                            Text(L(field.titleKey)).frame(width: 130, alignment: .leading)
                        }
                        .toggleStyle(.checkbox)
                        TextField(L(field.placeholderKey), text: textBinding(for: field))
                            .textFieldStyle(.roundedBorder)
                            .disabled(!enabled.contains(field))
                    }
                }
            }

            Text(L("batch.hint"))
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            if let error {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.danger)
            }

            HStack {
                Spacer()
                Button(L("common.cancel")) { dismiss() }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(L("batch.apply")) { apply() }
                    .buttonStyle(AccentButtonStyle())
                    .mouseOnlyAction()
                    .disabled(currentEdit.isEmpty || count == 0)
            }
        }
        .padding(24)
        .frame(width: 520)
        .background(Theme.background)
    }

    private var currentEdit: BatchEdit {
        var edit = BatchEdit()
        edit.dateMode = dateMode
        edit.date = date
        edit.shiftHours = shiftHours
        func value(_ field: Field) -> String? {
            guard enabled.contains(field) else { return nil }
            let text = (values[field] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        edit.make = value(.make)
        edit.model = value(.model)
        edit.lens = value(.lens)
        edit.exposureTime = value(.exposureTime)
        edit.fNumber = value(.fNumber)
        edit.iso = value(.iso)
        edit.focalLength = value(.focalLength)
        edit.author = value(.author)
        return edit
    }

    private func binding(for field: Field) -> Binding<Bool> {
        Binding(
            get: { enabled.contains(field) },
            set: { if $0 { enabled.insert(field) } else { enabled.remove(field) } }
        )
    }

    private func textBinding(for field: Field) -> Binding<String> {
        Binding(get: { values[field] ?? "" }, set: { values[field] = $0 })
    }

    private func apply() {
        guard !InputGuard.isKeyboardEvent else { return }
        let edit = currentEdit
        if let problem = edit.validate() {
            error = switch problem {
            case .exposure: L("batch.error.exposure")
            case .fNumber: L("batch.error.fnumber")
            case .iso: L("batch.error.iso")
            case .focalLength: L("batch.error.focal")
            case .shift: L("batch.error.shift")
            }
            return
        }
        model.media.applyBatch(edit)
        dismiss()
    }
}
