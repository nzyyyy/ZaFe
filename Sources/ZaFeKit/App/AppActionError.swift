import Foundation

enum AppActionError: LocalizedError {
    case invalidRequest
    case missingRecord

    var errorDescription: String? {
        switch self {
        case .invalidRequest: "操作参数无效。"
        case .missingRecord: "找不到对应的记录。"
        }
    }
}
