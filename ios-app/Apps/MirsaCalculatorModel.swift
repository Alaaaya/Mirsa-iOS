import Foundation

/// Pocket calculator state. Only freshly typed, standalone digits can be a code.
struct MirsaCalculatorModel {
    private(set) var display = "0"
    private var accumulator: Double?
    private var operation: String?
    private var replacing = true
    private var digits: String?
    private var completed = false

    mutating func takeCodeCandidate() -> String? {
        defer { digits = nil }
        guard operation == nil, !completed else { return nil }
        return digits
    }

    mutating func clear() { self = Self() }

    mutating func press(_ key: String) {
        if key == "AC" { clear(); return }
        if key.count == 1, key.first?.isNumber == true {
            if replacing {
                display = key; replacing = false
                digits = operation == nil ? key : nil
                completed = false
            } else if display.count < 16 && (digits?.count ?? 0) < 16 {
                display = display == "0" ? key : display + key
                if digits != nil { digits! += key }
            }
            return
        }
        digits = nil
        if key == "." {
            if replacing { display = "0"; replacing = false; completed = false }
            if !display.contains(".") { display += "." }
            return
        }
        if key == "±" { display = formatted(-(Double(display) ?? 0)); return }
        if key == "%" { display = formatted((Double(display) ?? 0) / 100); return }
        if ["+", "−", "×", "÷"].contains(key) {
            if !replacing, operation != nil { calculate() }
            accumulator = Double(display)
            operation = key; replacing = true; completed = false
        } else if key == "=" {
            calculate()
            operation = nil; accumulator = nil; replacing = true; completed = true
        }
    }

    private mutating func calculate() {
        guard let lhs = accumulator, let op = operation, let rhs = Double(display) else { return }
        let result: Double
        switch op {
        case "+": result = lhs + rhs
        case "−": result = lhs - rhs
        case "×": result = lhs * rhs
        default: result = lhs / rhs
        }
        display = formatted(result)
    }

    private func formatted(_ value: Double) -> String {
        value.isFinite ? String(format: "%.12g", locale: Locale(identifier: "en_US_POSIX"), value) : "Error"
    }
}


/// No UI hint. Any out-of-order key cancels the exact recovery sequence.
struct MirsaCalculatorRecoverySequence {
    private var position = 0
    mutating func clear() { position = 0 }
    mutating func press(_ key: String) -> Bool {
        let expected = position < 5 ? "+" : (position < 10 ? "−" : "=")
        guard key == expected else { position = key == "+" ? 1 : 0; return false }
        position += 1
        if position == 15 { position = 0; return true }
        return false
    }
}
