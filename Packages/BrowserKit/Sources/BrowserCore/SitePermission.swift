import Foundation

/// Something a site has to ask for, and how the answers a site already has settle a new question.
public enum SitePermission: String, Codable, Sendable {
    case camera, microphone, cameraAndMicrophone, motion

    public var title: String {
        switch self {
        case .camera: String(localized: "use your camera")
        case .microphone: String(localized: "use your microphone")
        case .cameraAndMicrophone: String(localized: "use your camera and microphone")
        case .motion: String(localized: "access motion and orientation")
        }
    }

    /// The remembered answer, or nil when the site has to ask. Allowing the camera and microphone together
    /// allows either one, and allowing each allows both. Refusing both doesn't: you may still share one.
    func answer(in answers: [String: Bool]) -> Bool? {
        if let own = answers[rawValue] { return own }
        switch self {
        case .camera, .microphone:
            return answers[Self.cameraAndMicrophone.rawValue] == true ? true : nil
        case .cameraAndMicrophone:
            return answers[Self.camera.rawValue] == true && answers[Self.microphone.rawValue] == true ? true : nil
        case .motion:
            return nil
        }
    }

    func remember(_ allowed: Bool, in answers: inout [String: Bool]) {
        if self == .cameraAndMicrophone, allowed {
            // The newer answer covers both, so an older one about either no longer counts.
            answers[Self.camera.rawValue] = nil
            answers[Self.microphone.rawValue] = nil
        }
        answers[rawValue] = allowed
    }
}
