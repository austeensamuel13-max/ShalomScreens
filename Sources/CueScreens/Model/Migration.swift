import Foundation

/// Early development builds were named CueScreen. On the first launch as CueScreens (the module name Churchfront
/// Screens still uses), the newest earlier library, recordings and
/// preferences are copied across: copied, never moved, so an earlier copy of the app still in use keeps working.
/// Keychain entries come over one at a time, the first time each is read (`Keychain.get`). Nothing under an earlier
/// name is changed or deleted.
enum Migration {
    /// Newest first: the first one found on disk wins.
    static let oldNames = ["CueScreen"]
    static let oldBundleIDs = ["com.churchfront.cuescreen"]
    private static let doneKey = "migratedToCueScreens"

    static func runOnce() {
        let env = ProcessInfo.processInfo.environment
        // Test runs point at a throwaway library and must never touch the real one.
        guard env["CUESCREENS_LIBRARY"] == nil else { return }
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: doneKey) else { return }

        let fm = FileManager.default
        for dir in [FileManager.SearchPathDirectory.documentDirectory, .moviesDirectory, .applicationSupportDirectory] {
            guard let base = fm.urls(for: dir, in: .userDomainMask).first else { continue }
            let new = base.appendingPathComponent("CueScreens")
            guard !fm.fileExists(atPath: new.path) else { continue }
            for name in oldNames {
                let old = base.appendingPathComponent(name)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: old.path, isDirectory: &isDir), isDir.boolValue {
                    try? fm.copyItem(at: old, to: new)
                    // The bridge file names a running copy of the app; the new one writes its own.
                    if dir == .applicationSupportDirectory { try? fm.removeItem(at: new.appendingPathComponent("bridge.json")) }
                    break
                }
            }
        }

        for id in oldBundleIDs {
            guard let old = defaults.persistentDomain(forName: id) else { continue }
            // Migration bookkeeping stays behind, so keychain entries still come across.
            for (key, value) in old where defaults.object(forKey: key) == nil
                && !key.hasPrefix("keychainMigrated.") && !key.hasPrefix("migrated") {
                defaults.set(value, forKey: key)
            }
        }
        defaults.set(true, forKey: doneKey)
    }
}
