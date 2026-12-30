import Foundation

/// Decimal shifts are exact, even for a previously saved Int64.max.
enum ReminderUnit: String, CaseIterable {
    case token, tenThousand, million, hundredMillion

    var title: String {
        switch self {
        case .token: "Token"
        case .tenThousand: "万"
        case .million: "百万"
        case .hundredMillion: "亿"
        }
    }

    private var places: Int {
        switch self {
        case .token: 0
        case .tenThousand: 4
        case .million: 6
        case .hundredMillion: 8
        }
    }

    enum InputError: Error {
        case invalid, fraction, overflow
        var message: String {
            switch self {
            case .invalid: "请输入正数，Token 单位须为整数"
            case .fraction: "换算结果须为整数 Token，不能含零头"
            case .overflow: "超出上限，请输入更小的正整数 Token"
            }
        }
    }

    func tokens(_ input: String) throws(InputError) -> Int64 {
        let parts = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 1 || places > 0,
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } })
        else { throw .invalid }
        let fraction = parts.count == 2 ? parts[1] : ""
        guard fraction.dropFirst(places).allSatisfy({ $0 == "0" }) else { throw .fraction }
        let significant = fraction.prefix(places)
        let digits = String(parts[0]) + String(significant) + String(repeating: "0", count: places - significant.count)
        guard let result = Int64(digits) else { throw .overflow }
        guard result > 0 else { throw .invalid }
        return result
    }

    func text(for tokens: Int64) -> String {
        let digits = String(tokens)
        guard places > 0 else { return digits }
        let padded = String(repeating: "0", count: max(0, places + 1 - digits.count)) + digits
        var fraction = padded.suffix(places)
        while fraction.last == "0" { fraction.removeLast() }
        return String(padded.dropLast(places)) + (fraction.isEmpty ? "" : "." + String(fraction))
    }
}
