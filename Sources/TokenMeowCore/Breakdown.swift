import Foundation

/// Disjoint provider counts, normalized after the reader has verified an increment.
public enum TokenSplit: Sendable, Equatable {
    case measured(newInput: Int64, cacheRead: Int64, cacheWrite: Int64, output: Int64)
    case missing, conflicting
}

public struct TokenComposition: Sendable, Equatable {
    public private(set) var newInput: Int128 = 0
    public private(set) var cacheRead: Int128 = 0
    public private(set) var cacheWrite: Int128 = 0
    public private(set) var output: Int128 = 0
    public private(set) var missing: Int128 = 0
    public private(set) var conflicting: Int128 = 0
    public var measured: Int128 { newInput + cacheRead + cacheWrite + output }

    mutating func add(_ event: UsageEvent) {
        let amount = Int128(event.tokens)
        switch event.split {
        case .missing: missing += amount
        case .conflicting: conflicting += amount
        case let .measured(input, read, write, out):
            // Reject the entire split if it cannot account for this event.
            // Checking only at model level could let opposing errors cancel.
            guard input >= 0, read >= 0, write >= 0, out >= 0,
                  Int128(input) + Int128(read) + Int128(write) + Int128(out) == amount else {
                conflicting += amount
                return
            }
            newInput += Int128(input)
            cacheRead += Int128(read)
            cacheWrite += Int128(write)
            output += Int128(out)
        }
    }

    mutating func merge(_ other: Self) {
        newInput += other.newInput
        cacheRead += other.cacheRead
        cacheWrite += other.cacheWrite
        output += other.output
        missing += other.missing
        conflicting += other.conflicting
    }
}

/// At most Int.max positive Int64 events fit in a snapshot. Even their
/// theoretical sum fits in Int128. No intermediate total narrows to Int64.
public struct UsageAmount: Sendable, Equatable {
    public private(set) var tokens: Int128 = 0
    public private(set) var composition = TokenComposition()
    public private(set) var count = 0
    public private(set) var issues: [Issue: Int] = [:]
    /// These subsets may overlap. Both are already included in tokens.
    public private(set) var provisionalTokens: Int128 = 0
    public private(set) var cachedTokens: Int128 = 0
    public var exceedsInt64: Bool { tokens > Int128(Int64.max) }

    mutating func add(_ event: UsageEvent, cachedSource: Bool) {
        let value = Int128(event.tokens)
        tokens += value
        composition.add(event)
        count += 1
        for issue in event.issues { issues[issue, default: 0] += 1 }
        if event.issues.contains(.missingFinal) { provisionalTokens += value }
        if cachedSource || event.issues.contains(.staleHistory) { cachedTokens += value }
    }

    mutating func merge(_ other: Self) {
        tokens += other.tokens
        composition.merge(other.composition)
        count += other.count
        issues.merge(other.issues, uniquingKeysWith: +)
        provisionalTokens += other.provisionalTokens
        cachedTokens += other.cachedTokens
    }

    func share(of whole: Self) -> UsageShare {
        UsageShare(numerator: tokens, denominator: whole.tokens)
    }
}

/// Exact, unreduced ratio. Only populated models have a share.
public struct UsageShare: Sendable, Equatable {
    public let numerator: Int128
    public let denominator: Int128
    public var fraction: Double { Double(numerator) / Double(denominator) }
}

public struct ModelUsage: Sendable, Identifiable, Equatable {
    public let id: ModelKey
    public var name: String { id.label }
    public let amount: UsageAmount
    /// Relative to the total shown alongside this list.
    public let share: UsageShare
}

public struct ModelKey: Sendable, Hashable, Comparable {
    public let name: String?
    public var label: String { name ?? "未知模型" }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        guard let right = rhs.name else { return lhs.name != nil }
        return lhs.name.map { $0 < right } ?? false
    }
}
