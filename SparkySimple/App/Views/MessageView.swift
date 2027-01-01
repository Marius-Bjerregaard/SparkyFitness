import SparkyKit
import SwiftUI

struct MessageView: View, Equatable {
    let message: ChatMessage
    let isLatest: Bool
    let canAnswer: Bool
    let isUnclear: Bool
    let onAnswer: (_ callID: String, _ allow: Bool) -> Void
    let onChoose: (String) -> Void

    /// While an answer arrives, only the message that changes is drawn again.
    nonisolated static func == (one: MessageView, other: MessageView) -> Bool {
        one.message == other.message && one.isLatest == other.isLatest
            && one.canAnswer == other.canAnswer && one.isUnclear == other.isUnclear
    }

    var body: some View {
        switch message.role {
        case .user: userMessage
        case .assistant: assistantMessage
        }
    }

    private var userMessage: some View {
        VStack(alignment: .trailing, spacing: 6) {
            ForEach(Array(message.parts.enumerated()), id: \.offset) { _, part in
                if part.type == "file" { PictureView(part: part) }
            }
            if !message.text.isEmpty {
                Text(message.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.tint.opacity(0.16), in: .rect(cornerRadius: 20))
            }
            if message.isStopped {
                Text("Stoppet").font(.caption).foregroundStyle(.secondary)
            } else if isUnclear {
                Text("Svaret gik i stå. Måske gemt. Se dagens tal.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 48)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var assistantMessage: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let name = message.coachName {
                Label(name, systemImage: "sun.max")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(message.parts.enumerated()), id: \.offset) { _, part in
                if let text = part.text, !text.isEmpty {
                    MarkdownView(text: text)
                } else if let call = ToolCall(part) {
                    ToolCallView(
                        call: call, summary: message.approvalSummary(for: part),
                        isLatest: isLatest, canAnswer: canAnswer, onAnswer: onAnswer,
                        onChoose: onChoose)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PictureView: View {
    let part: MessagePart
    @State private var image: UIImage?

    var body: some View {
        Color.clear
            .frame(width: 200, height: 200)
            .background(.fill.tertiary)
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
            }
            .clipShape(.rect(cornerRadius: 20))
            .accessibilityElement()
            .accessibilityLabel("Dit billede")
            .accessibilityAddTraits(.isImage)
            .task {
                guard image == nil, let data = part.imageData else { return }
                image = await Picture.thumbnail(of: data)
            }
    }
}

private struct MarkdownView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(MarkdownBlock.blocks(in: text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .paragraph(let text):
                    Text(inline(text))
                case .heading(let text):
                    Text(inline(text)).font(.headline)
                case .item(let marker, let text):
                    HStack(alignment: .firstTextBaseline) {
                        Text(marker).foregroundStyle(.secondary)
                        Text(inline(text))
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .textSelection(.enabled)
    }

    private func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

private struct ToolCallView: View {
    let call: ToolCall
    let summary: (text: String, isDelete: Bool)?
    let isLatest: Bool
    let canAnswer: Bool
    let onAnswer: (_ callID: String, _ allow: Bool) -> Void
    let onChoose: (String) -> Void

    var body: some View {
        switch (call.kind, call.status) {
        case (_, .waiting):
            approval
        case (.question(let options), _):
            if isLatest { choices(options) }
        case (.estimate(let calories), .done):
            estimate(calories)
        case (_, .denied):
            line("Du sagde nej. Intet er ændret.", icon: "hand.raised")
        case (.change(let title), .done):
            line(title, icon: "checkmark.circle.fill", tinted: true)
        case (.change, .failed):
            line("Det blev ikke gemt.", icon: "arrow.uturn.backward.circle")
        case (.change, .unknown):
            line("Måske gemt. Se dagens tal.", icon: "questionmark.circle")
        default:
            EmptyView()
        }
    }

    private func line(_ text: String, icon: String, tinted: Bool = false) -> some View {
        Label {
            Text(text).foregroundStyle(.secondary)
        } icon: {
            Image(systemName: icon)
                .foregroundStyle(tinted ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        }
        .font(.subheadline)
    }

    private var approval: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Sparky vil \(summary?.isDelete == true ? "slette" : "ændre") noget i \(call.subject)")
                    .font(.headline)
                if let summary {
                    Text(summary.text)
                }
            }
            if canAnswer {
                HStack {
                    Button("Afvis") { onAnswer(call.id, false) }
                        .buttonStyle(.bordered)
                    Button(summary?.isDelete == true ? "Tillad sletning" : "Tillad") {
                        onAnswer(call.id, true)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .controlSize(.large)
            } else {
                Text("Ikke udført")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.fill.tertiary, in: .rect(cornerRadius: 20))
    }

    /// The official apps show a card here. This one only needs a yes.
    private func estimate(_ calories: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            line(
                "Cirka \(calories.formatted(.number.precision(.fractionLength(0)))) kcal. Ikke skrevet ind endnu.",
                icon: "fork.knife")
            if isLatest { choices(["Skriv det ind som ét måltid"]) }
        }
    }

    private func choices(_ options: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(options, id: \.self) { option in
                Button(option) { onChoose(option) }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
            }
        }
    }
}
