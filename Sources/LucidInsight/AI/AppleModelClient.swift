import Foundation
import FoundationModels

/// The real client: Apple's on-device model (SystemLanguageModel). No network, no keys. Guided generation through
/// a DynamicGenerationSchema (the @Generable macro plugin is not in the Command Line Tools).
public struct AppleModelClient: AIModelClient {
    public init() {}

    public var availability: AIAvailability {
        switch SystemLanguageModel.default.availability {
        case .available: return .available
        case .unavailable(.deviceNotEligible): return .deviceNotEligible
        case .unavailable(.appleIntelligenceNotEnabled): return .appleIntelligenceOff
        case .unavailable(.modelNotReady): return .modelNotReady
        case .unavailable: return .unknown
        }
    }

    static func schema() throws -> GenerationSchema {
        let root = DynamicGenerationSchema(name: "ProcessGuess", description: "A short guess about one macOS process", properties: [
            .init(name: "explanation", description: "One or two plain sentences, at most 200 characters",
                  schema: DynamicGenerationSchema(type: String.self)),
            .init(name: "category", description: "Closest category",
                  schema: DynamicGenerationSchema(name: "Category", anyOf: AICategory.allCases.map(\.rawValue))),
            .init(name: "safeToQuit", description: "True only for a normal user app or helper that is normally safe to quit",
                  schema: DynamicGenerationSchema(type: Bool.self)),
        ])
        return try GenerationSchema(root: root, dependencies: [])
    }

    public func generate(instructions: String, prompt: String) async throws -> AIRawGuess {
        let session = LanguageModelSession(model: .default, instructions: instructions)
        let r = try await session.respond(to: prompt, schema: try Self.schema(),
                                          options: GenerationOptions(temperature: 0.2, maximumResponseTokens: 120))
        let c = r.content
        return AIRawGuess(explanation: try c.value(String.self, forProperty: "explanation"),
                          category: try c.value(String.self, forProperty: "category"),
                          safeToQuit: try c.value(Bool.self, forProperty: "safeToQuit"))
    }
}
