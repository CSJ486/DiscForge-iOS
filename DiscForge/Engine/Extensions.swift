import Foundation

/// Kotlin `System.currentTimeMillis()`.
func nowMillis() -> Int {
    Int((Date().timeIntervalSince1970 * 1000.0).rounded(.down))
}

// MARK: - Comparable coercion (Kotlin coerceIn / coerceAtLeast / coerceAtMost)

extension Comparable {
    func coerceIn(_ lower: Self, _ upper: Self) -> Self {
        if self < lower { return lower }
        if self > upper { return upper }
        return self
    }

    func coerceAtLeast(_ lower: Self) -> Self {
        self < lower ? lower : self
    }

    func coerceAtMost(_ upper: Self) -> Self {
        self > upper ? upper : self
    }
}

// MARK: - String helpers mirroring the Kotlin stdlib calls used by the Android sources

extension String {
    var isBlank: Bool {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func substringAfterLast(_ delimiter: String, missingDelimiterValue: String? = nil) -> String {
        guard !delimiter.isEmpty, let range = self.range(of: delimiter, options: .backwards) else {
            return missingDelimiterValue ?? self
        }
        return String(self[range.upperBound...])
    }

    func substringBeforeLast(_ delimiter: String, missingDelimiterValue: String? = nil) -> String {
        guard !delimiter.isEmpty, let range = self.range(of: delimiter, options: .backwards) else {
            return missingDelimiterValue ?? self
        }
        return String(self[..<range.lowerBound])
    }

    func substringAfter(_ delimiter: String, missingDelimiterValue: String? = nil) -> String {
        guard !delimiter.isEmpty, let range = self.range(of: delimiter) else {
            return missingDelimiterValue ?? self
        }
        return String(self[range.upperBound...])
    }

    func substringBefore(_ delimiter: String, missingDelimiterValue: String? = nil) -> String {
        guard !delimiter.isEmpty, let range = self.range(of: delimiter) else {
            return missingDelimiterValue ?? self
        }
        return String(self[..<range.lowerBound])
    }

    func removePrefix(_ prefix: String) -> String {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : self
    }

    func removeSuffix(_ suffix: String) -> String {
        hasSuffix(suffix) ? String(dropLast(suffix.count)) : self
    }

    /// Kotlin `trim('/')`-style removal of a set of characters from both ends.
    func trimmingCharacters(inString characters: String) -> String {
        trimmingCharacters(in: CharacterSet(charactersIn: characters))
    }

    /// Kotlin `take(n)`.
    func take(_ n: Int) -> String {
        n <= 0 ? "" : String(prefix(n))
    }

    /// Kotlin `takeLast(n)`.
    func takeLast(_ n: Int) -> String {
        n <= 0 ? "" : String(suffix(n))
    }

    /// Kotlin `drop(n)`.
    func drop(_ n: Int) -> String {
        n <= 0 ? self : String(dropFirst(n))
    }

    /// Kotlin `padStart(length, padChar)`.
    func padStart(_ length: Int, _ padChar: Character = " ") -> String {
        let missing = length - count
        return missing > 0 ? String(repeating: padChar, count: missing) + self : self
    }

    /// Kotlin `padEnd(length, padChar)`.
    func padEnd(_ length: Int, _ padChar: Character = " ") -> String {
        let missing = length - count
        return missing > 0 ? self + String(repeating: padChar, count: missing) : self
    }

    /// Kotlin `equals(other, ignoreCase = true)`.
    func equalsIgnoreCase(_ other: String) -> Bool {
        caseInsensitiveCompare(other) == .orderedSame
    }

    /// Kotlin `String.compareTo` (lexicographic by UTF-16 code unit). Negative, zero or positive.
    func utf16CompareTo(_ other: String) -> Int {
        var lhs = self.utf16.makeIterator()
        var rhs = other.utf16.makeIterator()
        while true {
            let a = lhs.next()
            let b = rhs.next()
            switch (a, b) {
            case (nil, nil): return 0
            case (nil, _): return -1
            case (_, nil): return 1
            case (let x?, let y?):
                if x != y { return Int(x) - Int(y) }
            }
        }
    }

    /// Kotlin `String.length` (number of UTF-16 code units).
    var utf16Length: Int { utf16.count }
}

// MARK: - Byte array helpers

extension Array where Element == UInt8 {
    /// Lower-case hex string.
    func toHex() -> String {
        var out = ""
        out.reserveCapacity(count * 2)
        let digits = "0123456789abcdef".map { $0 }
        for b in self {
            out.append(digits[Int(b >> 4)])
            out.append(digits[Int(b & 0x0F)])
        }
        return out
    }

    /// Kotlin `ByteArray.copyOf(newSize)`: truncates or zero-pads.
    func copyOf(_ newSize: Int) -> [UInt8] {
        if newSize <= count { return Array(self[0..<Swift.max(newSize, 0)]) }
        return self + [UInt8](repeating: 0, count: newSize - count)
    }

    /// Kotlin `ByteArray.copyOfRange(from, to)` (end exclusive).
    func copyOfRange(_ from: Int, _ to: Int) -> [UInt8] {
        if from >= to { return [] }
        return Array(self[from..<to])
    }

    /// Kotlin `ByteArray.fill(value, fromIndex, toIndex)` (end exclusive).
    mutating func fill(_ value: UInt8, from: Int, to: Int) {
        if from >= to { return }
        for i in from..<to { self[i] = value }
    }

    /// Kotlin `System.arraycopy(src, srcPos, this, destPos, length)`.
    mutating func copyBytes(from source: [UInt8], sourceOffset: Int, destOffset: Int, length: Int) {
        if length <= 0 { return }
        replaceSubrange(destOffset..<(destOffset + length), with: source[sourceOffset..<(sourceOffset + length)])
    }
}

extension Data {
    var bytes: [UInt8] { [UInt8](self) }
}
