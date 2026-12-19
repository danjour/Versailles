import Foundation
import VersaillesCore

/// A tool definition passed in a `RichGenerationRequest`.
///
/// Local adapter type for Phase 1b while the frozen v1 `GeneratorProvider` contract uses
/// canonical action lines rather than tool calling.
public struct ToolDefinition: Hashable, Codable, Sendable {
    public var name: String
    public var description: String
    /// JSON Schema describing the tool arguments object.
    public var parametersJSON: String

    public init(name: String, description: String = "", parametersJSON: String = #"{"type":"object","properties":{}}"#) {
        self.name = name
        self.description = description
        self.parametersJSON = parametersJSON
    }
}

/// How the model may choose among provided tools.
public enum ToolChoice: Hashable, Codable, Sendable {
    case auto
    case none
    case required
    case named(String)
}

/// A generation request augmented with optional tool definitions.
public struct RichGenerationRequest: Hashable, Codable, Sendable {
    public var base: GenerationRequest
    public var tools: [ToolDefinition]
    public var toolChoice: ToolChoice?

    public init(
        base: GenerationRequest,
        tools: [ToolDefinition] = [],
        toolChoice: ToolChoice? = nil
    ) {
        self.base = base
        self.tools = tools
        self.toolChoice = toolChoice
    }
}

/// An incremental chunk of a streamed tool call.
public struct ToolCallDelta: Hashable, Codable, Sendable {
    public var index: Int
    public var id: String?
    public var name: String?
    public var argumentsDelta: String

    public init(index: Int, id: String? = nil, name: String? = nil, argumentsDelta: String = "") {
        self.index = index
        self.id = id
        self.name = name
        self.argumentsDelta = argumentsDelta
    }
}

/// A completed tool call assembled from one or more streaming deltas.
public struct ToolCall: Hashable, Codable, Sendable {
    public var id: String
    public var name: String
    public var argumentsJSON: String

    public init(id: String, name: String, argumentsJSON: String) {
        self.id = id
        self.name = name
        self.argumentsJSON = argumentsJSON
    }
}

/// A streaming event supporting both text and tool calls.
public enum RichGenerationEvent: Hashable, Codable, Sendable {
    case textDelta(String)
    case toolCallDelta(ToolCallDelta)
    case toolCallCompleted(ToolCall)
    case finished(GenerationUsage)
}

/// Accumulates fragmented streaming tool-call deltas into completed `ToolCall` values.
public struct ToolCallAccumulator: Sendable {
    private struct Partial: Sendable {
        var id: String?
        var name: String?
        var arguments = ""
        var completed = false
    }

    private var partials: [Int: Partial] = [:]

    public init() {}

    /// Appends one delta fragment for a tool call index.
    public mutating func append(_ delta: ToolCallDelta) {
        var entry = partials[delta.index] ?? Partial()
        if let id = delta.id, !id.isEmpty {
            entry.id = id
        }
        if let name = delta.name, !name.isEmpty {
            entry.name = name
        }
        if !delta.argumentsDelta.isEmpty {
            entry.arguments.append(contentsOf: delta.argumentsDelta)
        }
        partials[delta.index] = entry
    }

    /// Finalizes and returns the tool call at `index`, if present and not already finalized.
    public mutating func finalize(index: Int) -> ToolCall? {
        guard var entry = partials[index], !entry.completed, let name = entry.name, !name.isEmpty else {
            return nil
        }
        entry.completed = true
        partials[index] = entry
        let resolvedID = entry.id ?? "call_\(index)"
        let resolvedArgs = entry.arguments.isEmpty ? "{}" : entry.arguments
        return ToolCall(id: resolvedID, name: name, argumentsJSON: resolvedArgs)
    }

    /// Finalizes all pending tool calls in ascending index order.
    public mutating func finalizeAll() -> [ToolCall] {
        let indices = partials.keys.sorted()
        var completed: [ToolCall] = []
        for index in indices {
            if let call = finalize(index: index) {
                completed.append(call)
            }
        }
        return completed
    }
}
