import SwiftUI
// TEMPORARY: wired to the real services once the control, output and import layers land.
@MainActor enum ControlServicesHook { static func start() { ControlServices.shared.start() } }
@MainActor enum OutputHooks {
    struct Device { var index: Int; var name: String; var keying: Bool }
    static func deckLinkDevices() -> [Device] {
        DeckLinkOutputs.shared.devices.map { Device(index: $0.index, name: $0.name, keying: $0.supportsKeying) }
    }
    static func deckLinkNote() -> String {
        let d = DeckLinkOutputs.shared
        if !d.builtWithSDK { return "This build has no Blackmagic driver. See Vendor/DeckLinkSDK/README.md." }
        if let e = d.lastError { return e }
        return d.running.values.joined(separator: "\n")
    }
}
