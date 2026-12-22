import Foundation

struct ExposureSetting: Equatable {
    var current = ""
    var choices: [String] = []
}

/// Camera status collected from getEvent. Items are matched by their "type"
/// because the position of each item differs between models and API versions.
struct CameraState: Equatable {
    var status = ""
    var shootMode = ""
    var iso = ExposureSetting()
    var shutter = ExposureSetting()
    var aperture = ExposureSetting()
    var batteryPercent: Int?
    var recordableMinutes: Int?
    var apis: Set<String>?

    var isRecording: Bool { status == "MovieRecording" }

    mutating func apply(event items: [Any]) {
        for item in items {
            if let nested = item as? [Any] {
                apply(event: nested)
            } else if let object = item as? [String: Any], let type = object["type"] as? String {
                apply(type: type, object)
            }
        }
    }

    private mutating func apply(type: String, _ o: [String: Any]) {
        switch type {
        case "availableApiList":
            if let names = o["names"] as? [String] { apis = Set(names) }
        case "cameraStatus":
            if let value = o["cameraStatus"] as? String { status = value }
        case "shootMode":
            if let value = o["currentShootMode"] as? String { shootMode = value }
        case "isoSpeedRate":
            Self.update(&iso, o["currentIsoSpeedRate"], o["isoSpeedRateCandidates"])
        case "shutterSpeed":
            Self.update(&shutter, o["currentShutterSpeed"], o["shutterSpeedCandidates"])
        case "fNumber":
            Self.update(&aperture, o["currentFNumber"], o["fNumberCandidates"])
        case "batteryInfo":
            if let all = o["batteryInfo"] as? [[String: Any]], let first = all.first,
               let level = first["levelNumer"] as? Int, let full = first["levelDenom"] as? Int,
               full > 0, level >= 0 {
                batteryPercent = level * 100 / full
            }
        case "storageInformation":
            if let minutes = o["recordableTime"] as? Int, minutes >= 0 { recordableMinutes = minutes }
        default:
            break
        }
    }

    static func update(_ setting: inout ExposureSetting, _ current: Any?, _ choices: Any?) {
        if let value = current as? String { setting.current = value }
        if let values = choices as? [String] { setting.choices = values }
    }
}
