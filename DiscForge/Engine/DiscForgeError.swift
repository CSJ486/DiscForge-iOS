import Foundation

/// Replacement for the Kotlin IOException / IllegalStateException / IllegalArgumentException family.
/// Cooperative cancellation uses Swift's own `CancellationError` (`try Task.checkCancellation()`).
enum DiscForgeError: LocalizedError {
    case io(String)
    case invalidState(String)
    case invalidArgument(String)
    case unsupported(String)

    var errorDescription: String? {
        switch self {
        case .io(let message): return message
        case .invalidState(let message): return message
        case .invalidArgument(let message): return message
        case .unsupported(let message): return message
        }
    }
}

extension Error {
    /// Best human readable message, mirroring Kotlin `e.message ?: "..."`.
    var friendlyMessage: String {
        if let localized = self as? LocalizedError, let description = localized.errorDescription {
            return description
        }
        return (self as NSError).localizedDescription
    }
}
