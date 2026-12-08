// SPDX-License-Identifier: GPL-3.0-or-later

import KappeCore
import KappeIntelligence
import KappeLibrary
import KappeShelf
import SwiftUI

/// Ask your library (Ask-light.png): runs a question through KappeIntelligence's LibraryAsk and hands
/// the result to the LibraryModel. One question at a time; a new one replaces the one in flight.
@MainActor
enum LibraryAskService {
    private static var task: Task<Void, Never>?

    /// Shown only while Apple Intelligence is available and "Ask your library" is on.
    static var isAvailable: Bool {
        Settings.shared.askYourLibrary && IntelligenceService.shared.isAvailable
    }

    static func ask(_ model: LibraryModel) {
        let question = model.askQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        task?.cancel()
        guard !question.isEmpty, isAvailable, let store = AppServices.captureStore else { return }
        model.ask = AskDisplay(question: question, phase: .working)
        let includeText = Settings.shared.recognizeText
        task = Task {
            let result = await LibraryAsk.ask(question, store: store, model: SystemAskModel(), includeText: includeText)
            guard !Task.isCancelled, model.askMode, model.ask?.question == question else { return }
            let phase: AskDisplay.Phase = switch result.outcome {
            case .answered: .answered
            case .fallback: .fallback
            case .nothingFound: .nothingFound
            }
            model.ask = AskDisplay(question: question, phase: phase, answer: result.answer, ids: result.captures.map(\.id))
        }
    }

    /// Escape: clears the question and answer; with nothing to clear, leaves Ask.
    static func clear(_ model: LibraryModel) {
        task?.cancel()
        if model.askQuestion.isEmpty && model.ask == nil {
            model.askMode = false
        } else {
            model.askQuestion = ""
            model.ask = nil
        }
    }

    static func leave(_ model: LibraryModel) {
        task?.cancel()
        model.askMode = false
    }
}

/// "✦ Apple Intelligence", 11/500 with a 12 pt sparkles icon, 5 apart, secondary (Ask-light.png).
struct AppleIntelligenceLabel: View {
    var body: some View {
        HStack(spacing: 5) {
            Icon("sparkles", size: 12)
            Text("Apple Intelligence").font(.geist(.medium, 11))
        }
        .foregroundStyle(Theme.ink2)
        .accessibilityElement(children: .combine)
    }
}

/// Ask-light.png, centre: "3 captures match ✦ Apple Intelligence", the answer, one grid of the captures
/// it used (the best match selected) and "Found by meaning, not only by matching words. Runs on this Mac."
struct LibraryAskResults: View {
    @Bindable var model: LibraryModel
    let controller: LibraryWindowController
    @State private var width: CGFloat = 672

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s16) {
            HStack(alignment: .center, spacing: Theme.Space.s12) {
                Text(heading)
                    .font(.geist(.semibold, 15))
                    .foregroundStyle(model.ask?.phase == .working ? Theme.ink2 : Theme.ink)
                    .lineLimit(1)
                    .frame(minHeight: 20)   // 15 / 20
                if showsLabel { AppleIntelligenceLabel() }
            }
            if let line {
                Text(line)
                    .font(.geist(.regular, line == model.ask?.answer ? 13 : 12))
                    .lineSpacing(line == model.ask?.answer ? Theme.lineSpacing(19, size: 13) : 0)
                    .foregroundStyle(line == model.ask?.answer ? Theme.ink : Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if !model.visible.isEmpty {
                let columns = GridLayout.columns(for: Double(width))
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: GridLayout.columnGap, alignment: .top), count: columns),
                          alignment: .leading, spacing: Theme.Space.s24) {
                    ForEach(Array(model.visible.enumerated()), id: \.element.id) { index, capture in
                        LibrarySearchTile(model: model, controller: controller, capture: capture,
                                          askLine: Self.line(for: capture, best: index == 0 && model.ask?.phase == .answered))
                            .id(capture.id)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .onChange(of: columns, initial: true) { model.gridColumns = columns }
            }
            if model.ask?.phase == .answered {
                Text("Found by meaning, not only by matching words. Runs on this Mac.")
                    .font(.geist(.regular, 12))
                    .foregroundStyle(Theme.ink2)
            }
        }
    }

    private var heading: String {
        guard let ask = model.ask else { return "Ask about your captures" }
        switch ask.phase {
        case .working: return "Looking through your captures…"
        case .nothingFound: return "No captures match"
        case .answered, .fallback:
            let n = model.visible.count
            if n == 0 { return "No captures match" }
            return n == 1 ? "1 capture matches" : "\(n.formatted(.number)) captures match"
        }
    }

    private var showsLabel: Bool {
        guard let phase = model.ask?.phase else { return false }
        return phase == .working || phase == .answered
    }

    private var line: String? {
        guard let ask = model.ask else {
            return "Ask in plain words, for example “the error from the billing page last week”. Return asks, Escape clears."
        }
        switch ask.phase {
        case .working: return nil
        case .answered: return ask.answer
        case .fallback: return "Couldn’t write an answer. These captures match words in your question."
        case .nothingFound: return "Nothing in your library matches that question. Try other words, or search instead."
        }
    }

    /// The card's line: its Apple Intelligence description; the first answered card starts "Best match:".
    static func line(for capture: Capture, best: Bool) -> String? {
        guard let description = capture.aiDescription?.trimmingCharacters(in: .whitespacesAndNewlines), !description.isEmpty else {
            return nil
        }
        guard best else { return description }
        let first = description.prefix { $0 != " " }
        let lowered = ["A", "An", "The"].contains(first) ? first.lowercased() + description.dropFirst(first.count) : description
        return "Best match: " + lowered
    }
}
