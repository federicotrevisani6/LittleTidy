import Foundation

/// What each analyzer found, before ownership is resolved.
public struct SmartCareInputs: Sendable {
    public var entries: [SmartCareCardID: [SmartCareEntry]]
    public var states: [SmartCareCardID: SmartCareCardState]
    public var infoText: [SmartCareCardID: String]
    public var headlineText: [SmartCareCardID: String]

    public init(
        entries: [SmartCareCardID: [SmartCareEntry]] = [:],
        states: [SmartCareCardID: SmartCareCardState] = [:],
        infoText: [SmartCareCardID: String] = [:],
        headlineText: [SmartCareCardID: String] = [:]
    ) {
        self.entries = entries
        self.states = states
        self.infoText = infoText
        self.headlineText = headlineText
    }
}

/// Pure mapping from analyzer output to cards. It applies the count-once
/// precedence, derives each card's state and computes the headline.
public enum SmartCareBuilder {
    public static func cards(from inputs: SmartCareInputs) -> [SmartCareCard] {
        var claimed = ClaimedPaths()
        var cards: [SmartCareCard] = []

        for id in SmartCareCardID.allCases {
            let found = inputs.entries[id] ?? []
            var owned: [SmartCareEntry] = []
            owned.reserveCapacity(found.count)
            var newlyClaimed: [String] = []
            newlyClaimed.reserveCapacity(found.count)

            for entry in found {
                let normalized = normalize(entry.path)
                if !claimed.contains(normalized) {
                    owned.append(entry)
                    newlyClaimed.append(normalized)
                }
            }
            for normalized in newlyClaimed {
                claimed.insert(normalized)
            }

            let state = resolvedState(owned: owned, requested: inputs.states[id], hasInfo: inputs.infoText[id] != nil || inputs.headlineText[id] != nil)
            cards.append(SmartCareCard(
                cardID: id,
                state: state,
                entries: owned,
                infoText: inputs.infoText[id],
                headlineText: inputs.headlineText[id]
            ))
        }
        return cards
    }

    public static func headline(for cards: [SmartCareCard]) -> SmartCareHeadline {
        // The Trash is never part of the "safe" total: emptying it is permanent.
        let safe = cards
            .filter { $0.cardID != .trash }
            .reduce(Int64(0)) { $0 + $1.recommendedBytes }
        let review = cards.reduce(Int64(0)) { $0 + $1.reviewBytes }
        return SmartCareHeadline(safeBytes: safe, reviewBytes: review)
    }

    /// Tracks paths already claimed by higher-precedence cards in O(depth) per lookup:
    /// `exact` holds claimed paths (catches same path and descendants of a claimed folder);
    /// `ancestors` holds strict parent directories of claimed paths (catches a folder that
    /// contains an already-claimed child).
    private struct ClaimedPaths {
        private var exact: Set<String> = []
        private var ancestors: Set<String> = []

        func contains(_ normalized: String) -> Bool {
            if exact.contains(normalized) || ancestors.contains(normalized) {
                return true
            }
            var current = normalized[...]
            while let slash = current.lastIndex(of: "/"), slash > current.startIndex {
                current = current[..<slash]
                if exact.contains(String(current)) {
                    return true
                }
            }
            return false
        }

        mutating func insert(_ normalized: String) {
            exact.insert(normalized)
            var current = normalized[...]
            while let slash = current.lastIndex(of: "/"), slash > current.startIndex {
                current = current[..<slash]
                if !ancestors.insert(String(current)).inserted {
                    break
                }
            }
        }
    }

    private static func normalize(_ path: String) -> String {
        if path.hasPrefix("/"), !path.contains("//"), !path.contains("/.") {
            var end = path.endIndex
            while end > path.index(after: path.startIndex), path[path.index(before: end)] == "/" {
                end = path.index(before: end)
            }
            return end == path.endIndex ? path : String(path[..<end])
        }
        var result = URL(fileURLWithPath: path).standardizedFileURL.path
        while result.count > 1, result.hasSuffix("/") { result.removeLast() }
        return result
    }

    private static func resolvedState(
        owned: [SmartCareEntry],
        requested: SmartCareCardState?,
        hasInfo: Bool
    ) -> SmartCareCardState {
        switch requested {
        case .scanning, .needsAccess, .needsFolder, .failed, .blocked:
            // Unknown is never zero: these states keep their message.
            return requested ?? .ready
        case .ready, .empty, nil:
            return owned.isEmpty && !hasInfo ? .empty : .ready
        }
    }
}
