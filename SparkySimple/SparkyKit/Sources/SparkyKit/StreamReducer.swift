import Foundation

/// Builds the assistant's message from the events of one answer.
struct StreamReducer {
    enum Outcome: Equatable {
        case running, finished, aborted
        case failed(String)
    }

    private(set) var message: ChatMessage
    private(set) var outcome = Outcome.running
    private var textParts: [String: Int] = [:]

    init(continuing message: ChatMessage?) {
        self.message = message ?? ChatMessage(role: .assistant, parts: [])
    }

    mutating func apply(_ event: JSONValue) {
        if let metadata = event["messageMetadata"] {
            message.metadata = message.metadata.merging(metadata)
        }
        switch event["type"]?.string {
        case "start":
            if let id = event["messageId"]?.string { message.id = id }
        case "start-step":
            message.parts.append(MessagePart(["type": "step-start"]))
        case "text-start":
            append(event, type: "text")
        case "reasoning-start":
            append(event, type: "reasoning")
        case "text-delta", "reasoning-delta":
            guard let index = event["id"]?.string.flatMap({ textParts[$0] }) else { return }
            let text = message.parts[index].json["text"]?.string ?? ""
            message.parts[index].set("text", .string(text + (event["delta"]?.string ?? "")))
        case "text-end", "reasoning-end":
            guard let index = event["id"]?.string.flatMap({ textParts[$0] }) else { return }
            message.parts[index].set("state", "done")
            if let provider = event["providerMetadata"] {
                message.parts[index].set("providerMetadata", provider)
            }
        case "tool-input-start":
            tool(event) { $0.set("state", "input-streaming") }
        case "tool-input-available":
            tool(event) {
                $0.set("state", "input-available")
                $0.set("input", event["input"])
                if let provider = event["providerMetadata"] {
                    $0.set("callProviderMetadata", provider)
                }
            }
        case "tool-input-error":
            tool(event) {
                $0.set("state", "output-error")
                $0.set("input", event["input"])
                $0.set("errorText", event["errorText"])
            }
        case "tool-approval-request":
            tool(event) {
                $0.set("state", "approval-requested")
                $0.set("approval", ["id": event["approvalId"] ?? .null])
            }
        case "tool-output-available":
            tool(event) {
                $0.set("state", "output-available")
                $0.set("output", event["output"])
            }
        case "tool-output-error":
            tool(event) {
                $0.set("state", "output-error")
                $0.set("errorText", event["errorText"])
            }
        case "tool-output-denied":
            tool(event) { $0.set("state", "output-denied") }
        case "finish":
            outcome = .finished
        case "abort":
            outcome = .aborted
        case "error":
            outcome = .failed(event["errorText"]?.string ?? "")
        default:
            break
        }
    }

    private mutating func append(_ event: JSONValue, type: String) {
        guard let id = event["id"]?.string else { return }
        message.parts.append(
            MessagePart(["type": .string(type), "text": "", "state": "streaming"]))
        textParts[id] = message.parts.count - 1
    }

    private mutating func tool(_ event: JSONValue, change: (inout MessagePart) -> Void) {
        guard let callID = event["toolCallId"]?.string else { return }
        if let index = message.parts.lastIndex(where: { $0.toolCallID == callID }) {
            change(&message.parts[index])
        } else if let name = event["toolName"]?.string {
            var part = MessagePart([
                "type": .string("tool-" + name), "toolCallId": .string(callID),
            ])
            change(&part)
            message.parts.append(part)
        }
    }
}
