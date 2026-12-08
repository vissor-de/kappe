// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Turns one capture's input into a title and description. Replaced by a mock in tests: no test calls the model.
public protocol NamingModel: Sendable {
    /// Whether an image in the input is sent to the model (S4: the on-device model reads images on macOS 27).
    var readsImages: Bool { get }
    /// Stored with each result, e.g. "apple-on-device macOS 27.0.1".
    var version: String { get }
    func name(_ input: NamingInput) async throws -> RawNaming
}

/// The on-device Apple Intelligence model (FoundationModels, macOS 27).
/// One session per capture, so captures never share context.
public struct SystemNamingModel: NamingModel {
    public init() {}

    public var readsImages: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 27, *) { return SystemLanguageModel.default.capabilities.contains(.vision) }
        #endif
        return false
    }

    public var version: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "apple-on-device macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    public enum Failure: Error {
        case unavailable
    }

    public func name(_ input: NamingInput) async throws -> RawNaming {
        #if canImport(FoundationModels)
        if #available(macOS 27, *) {
            return try await Self.respond(input)
        }
        #endif
        throw Failure.unavailable
    }

    #if canImport(FoundationModels)
    @available(macOS 27, *)
    private static func respond(_ input: NamingInput) async throws -> RawNaming {
        let model = SystemLanguageModel.default
        let session = LanguageModelSession(model: model, instructions: NamingPrompt.instructions)
        let options = GenerationOptions(temperature: 0.2)
        let image = model.capabilities.contains(.vision) ? input.image : nil
        let text = NamingPrompt.text(for: input, hasImage: image != nil)
        let response: LanguageModelSession.Response<GeneratedNaming>
        if let image {
            response = try await session.respond(generating: GeneratedNaming.self, options: options) {
                text
                Attachment(image)
            }
        } else {
            response = try await session.respond(to: text, generating: GeneratedNaming.self, options: options)
        }
        return RawNaming(title: response.content.title, description: response.content.description)
    }
    #endif
}

#if canImport(FoundationModels)
/// Guided generation output. Tags are left out: neither the designs nor docs/02-architecture.md show them.
@available(macOS 27, *)
@Generable
struct GeneratedNaming {
    @Guide(description: "3 to 7 words in sentence case saying what the screen shows. No quotes, no period at the end.")
    var title: String
    @Guide(description: "One or two plain sentences, at most 220 characters, describing the screen for someone who cannot see it. Only facts visible on the screen.")
    var description: String
}
#endif
