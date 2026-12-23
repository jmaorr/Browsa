import Foundation
import FoundationModels

/// Apple's model on this Mac: whether it can be used.
enum AppleModel {
    /// Why it can't be used now, or nil when it can.
    static var problem: String? {
        switch SystemLanguageModel.default.availability {
        case .available: nil
        case .unavailable(.deviceNotEligible): String(localized: "This Mac can’t run Apple Intelligence.")
        case .unavailable(.appleIntelligenceNotEnabled): String(localized: "Turn on Apple Intelligence in System Settings to chat for free on this Mac.")
        case .unavailable(.modelNotReady): String(localized: "Apple Intelligence is still downloading. Try again in a little while.")
        case .unavailable: String(localized: "Apple Intelligence isn’t available right now.")
        }
    }
}
