import GitgemDesign
import GitgemModel
import SwiftUI

/// A button that shows how its action goes, in place: first the button, then a moment to undo it, then the result.
struct ActionButton: View {
    @Environment(AppModel.self) private var model
    let title: String
    let action: Action
    var kind = ButtonKind.plain
    var height: CGFloat = 22
    var grows = false
    /// Everything else that can be done here. Empty: a plain button.
    var menu: () -> [MenuEntry] = { [] }
    /// Runs instead of the action itself, for example to ask for a name first.
    var press: (() -> Void)?

    var body: some View {
        if let job = model.jobs[action.job] { JobStatus(job: job) { model.request(job.action) } } else { idle }
    }

    @ViewBuilder private var idle: some View {
        if menu().isEmpty { PushButton(title, kind: kind, height: height, grows: grows, action: start) } else { SplitButton(title, kind: kind, height: height, grows: grows, action: start, menu: menu) }
    }
    private func start() { if let press { press() } else { model.request(action) } }
}

/// How an action is going.
struct JobStatus: View {
    @Environment(AppModel.self) private var model
    let job: Job
    var retry: (() -> Void)?
    @State private var showsFailure = false

    var body: some View {
        HStack(spacing: 5) {
            switch job.phase {
            case .waiting:
                Spinner()
                PushButton("Undo", kind: .quiet, height: 21) { model.undo(job.id) }
            case .running(let progress):
                Spinner()
                if let progress { Text(progress).font(.small).monospacedDigit().foregroundStyle(Palette.secondary) }
            case .done(let result):
                IconView(.checkmark, size: 11, weight: .bold).foregroundStyle(Palette.good)
                if let result { Text(result).font(.tinyCode).foregroundStyle(Palette.secondary) }
            case .failed(let failure):
                FailureButton(job: job, isShown: $showsFailure, retry: retry) {
                    HStack(spacing: 4) {
                        IconView(.warning, size: 11)
                        Text(failure.title).font(.small).lineLimit(1).truncationMode(.tail)
                    }
                }
            }
        }
        .frame(minHeight: 21)
        .accessibilityElement(children: .contain)
    }
}

/// Something didn't work. A click tells why.
struct FailureButton<Label: View>: View {
    let job: Job
    @Binding var isShown: Bool
    var retry: (() -> Void)?
    @ViewBuilder let label: Label
    var body: some View {
        Button { isShown = true } label: { label.foregroundStyle(Palette.bad).contentShape(.rect) }
            .buttonStyle(.plain)
            .popover(isPresented: $isShown, arrowEdge: .bottom) { if let failure = job.failure { FailureView(failure: failure, job: job, retry: retry) } }
    }
}

extension Job {
    var failure: Failure? { if case .failed(let failure) = phase { failure } else { nil } }
}

/// What went wrong, in the tool's own words, and what can be done about it.
struct FailureView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let failure: Failure
    let job: Job
    var retry: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(failure.title).font(.system(size: 13, weight: .semibold))
            if !failure.detail.isEmpty {
                ScrollView { Text(failure.detail).font(.tinyCode).foregroundStyle(Palette.secondary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 180).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                PushButton("Dismiss") { close() }
                Spacer()
                // Once the files are there, trying again is all it takes.
                let isSyncing = if case .commit(_, let commission) = failure.remedy { commission.takesBack } else { false }
                if let remedy = failure.remedy {
                    PushButton(remedy.title(in: model), kind: isSyncing ? .plain : .primary) {
                        close()
                        model.request(remedy)
                    }
                }
                if let retry, failure.remedy == nil || isSyncing {
                    PushButton("Try Again", kind: .primary) {
                        close()
                        retry()
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 340)
    }
    private func close() {
        dismiss()
        model.dismiss(job.id)
    }
}
