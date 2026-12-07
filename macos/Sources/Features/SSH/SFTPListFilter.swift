#if os(macOS)
import Foundation

/// Only changes that affect the hosted list should replace its SwiftUI root.
struct SFTPFileListVersion: Equatable {
    let rows: UUID
    let selection: UUID
    let isLoading: Bool
}

/// Display matching only. File operations always retain their original path bytes.
struct SFTPListFilter: Sendable {
    var query = ""
    var isActive: Bool { !query.isEmpty }

    func matches(_ name: String) -> Bool {
        !isActive || name.range(of: query, options: .caseInsensitive) != nil
    }
}
#endif
