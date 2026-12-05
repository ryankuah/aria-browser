import Foundation

/// What Aria adds to web pages, set in the layout editor's WebView inspector and kept in the profile's database.
struct PageContentSettings: Codable, Equatable, Sendable {
    static let settingKey = "pageContent"
    static let videoSpeeds: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3]

    // Passwords
    /// Show saved logins under sign-in fields.
    var fillsPasswords = true
    /// Ask to save or update a password after signing in.
    var offersToSavePasswords = true
    /// Offer a generated password on sign-up and change-password forms.
    var suggestsStrongPasswords = true

    // Passkeys
    /// Let sites create and sign in with passkeys kept in Aria.
    var passkeysEnabled = true

    // Video
    /// A small speed control over videos, shown while the pointer is over one.
    var showsVideoController = true
    /// S, D, R, Z and X change speed and skip while a page has a video.
    var videoShortcuts = true
    /// A Picture in Picture button in the video control.
    var showsPictureInPicture = true
    /// The speed videos start at.
    var defaultVideoSpeed: Double = 1
    /// The last speed picked becomes the default.
    var remembersVideoSpeed = false

    init() {}

    init(from decoder: Decoder) throws {
        let fallback = PageContentSettings()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ defaultValue: T) -> T {
            (try? container.decodeIfPresent(T.self, forKey: key)) ?? defaultValue
        }
        fillsPasswords = value(.fillsPasswords, fallback.fillsPasswords)
        offersToSavePasswords = value(.offersToSavePasswords, fallback.offersToSavePasswords)
        suggestsStrongPasswords = value(.suggestsStrongPasswords, fallback.suggestsStrongPasswords)
        passkeysEnabled = value(.passkeysEnabled, fallback.passkeysEnabled)
        showsVideoController = value(.showsVideoController, fallback.showsVideoController)
        videoShortcuts = value(.videoShortcuts, fallback.videoShortcuts)
        showsPictureInPicture = value(.showsPictureInPicture, fallback.showsPictureInPicture)
        defaultVideoSpeed = Self.clampedSpeed(value(.defaultVideoSpeed, fallback.defaultVideoSpeed))
        remembersVideoSpeed = value(.remembersVideoSpeed, fallback.remembersVideoSpeed)
    }

    static func clampedSpeed(_ speed: Double) -> Double {
        guard speed.isFinite else { return 1 }
        return min(max((speed * 100).rounded() / 100, 0.25), 4)
    }

    static func decode(_ raw: String?) -> PageContentSettings {
        guard let data = raw?.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(PageContentSettings.self, from: data) else {
            return PageContentSettings()
        }
        return decoded
    }

    var encoded: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// What the in-page scripts read.
    var scriptJSON: String {
        let object: [String: Any] = [
            "fill": fillsPasswords,
            "save": offersToSavePasswords,
            "generate": suggestsStrongPasswords,
            "passkeys": passkeysEnabled,
            "videoController": showsVideoController,
            "videoShortcuts": videoShortcuts,
            "pip": showsPictureInPicture,
            "speed": defaultVideoSpeed,
        ]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}
