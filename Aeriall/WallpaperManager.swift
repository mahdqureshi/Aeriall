//
//  WallpaperManager.swift
//  Aeriall
//
//  Created by Codex on 1/18/26.
//

import AppKit
import Combine
import Darwin
import Foundation

@MainActor
final class WallpaperManager: ObservableObject {
    @Published var lightProfileSaved = false
    @Published var darkProfileSaved = false
    @Published var lightName = "Not set"
    @Published var darkName = "Not set"
    @Published var statusMessage: String?
    @Published var statusToken = UUID()

    private let fileManager = FileManager.default
    private let label = "com.aeriall.wallpaperswitch"

    private lazy var homeURL: URL = fileManager.homeDirectoryForCurrentUser
    private lazy var supportDir: URL = {
        fileManager
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Aeriall", isDirectory: true)
    }()
    private lazy var lightURL = supportDir.appendingPathComponent("light.plist")
    private lazy var darkURL = supportDir.appendingPathComponent("dark.plist")
    private lazy var scriptURL = supportDir.appendingPathComponent("switch_wallpaper.sh")
    private lazy var logURL = supportDir.appendingPathComponent("switch.log")
    private lazy var launchAgentURL = homeURL.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    private lazy var manifestURL = homeURL.appendingPathComponent("Library/Application Support/com.apple.wallpaper/aerials/manifest/entries.json")
    private lazy var stringsBundleURL = homeURL.appendingPathComponent("Library/Application Support/com.apple.wallpaper/aerials/manifest/TVIdleScreenStrings.bundle")
    private var assetNameCache: [String: String]?
    private var revertWorkItem: DispatchWorkItem?

    private var wallpaperIndexURL: URL {
        homeURL.appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")
    }

    init() {
        refreshStatus()
        ensureAutoSwitchEnabled(silent: true)
    }

    func refreshStatus() {
        lightProfileSaved = fileManager.fileExists(atPath: lightURL.path)
        darkProfileSaved = fileManager.fileExists(atPath: darkURL.path)
        lightName = profileName(from: lightURL)
        darkName = profileName(from: darkURL)
    }

    func captureLight() {
        captureAndApply(isDark: false)
    }

    func captureDark() {
        captureAndApply(isDark: true)
    }

    func openWallpaperSettings() {
        let deepLink = URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension")
        if let url = deepLink, NSWorkspace.shared.open(url) {
            return
        }

        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }

    private func captureAndApply(isDark: Bool) {
        let destination = isDark ? darkURL : lightURL
        let name = isDark ? "Dark" : "Light"
        statusMessage = nil

        guard fileManager.fileExists(atPath: wallpaperIndexURL.path) else {
            setStatus("Wallpaper index not found. Open System Settings and pick a live Aerial first.")
            return
        }

        let preApplyModeIsDark = inferredCurrentModeIsDark() ?? isSystemInDarkMode()

        do {
            try ensureSupportDir()
            try writeScript()
            try replaceItem(at: destination, with: wallpaperIndexURL)
            try applyProfile(isDark: isDark)
            scheduleRevertIfNeeded(afterApplying: isDark, currentModeIsDark: preApplyModeIsDark)
            setStatus("\(name) profile captured and applied.")
        } catch {
            setStatus("\(name) capture/apply failed: \(error.localizedDescription)")
        }

        refreshStatus()
    }

    private func ensureAutoSwitchEnabled(silent: Bool) {
        if !silent {
            statusMessage = nil
        }

        do {
            try ensureSupportDir()
            try writeScript()
            try writeLaunchAgent()

            let uid = Int(getuid())
            _ = try runCommand("/bin/launchctl", ["bootout", "gui/\(uid)", launchAgentURL.path], allowFailure: true)
            _ = try runCommand("/bin/launchctl", ["bootstrap", "gui/\(uid)", launchAgentURL.path])
            _ = try runCommand("/bin/launchctl", ["kickstart", "-k", "gui/\(uid)/\(label)"], allowFailure: true)

            if !silent {
                setStatus("Auto switch enabled.")
            }
        } catch {
            if !silent {
                setStatus("Auto switch failed: \(error.localizedDescription)")
            }
        }

        refreshStatus()
    }

    private func ensureSupportDir() throws {
        if !fileManager.fileExists(atPath: supportDir.path) {
            try fileManager.createDirectory(at: supportDir, withIntermediateDirectories: true)
        }
    }

    private func scheduleRevertIfNeeded(afterApplying appliedIsDark: Bool, currentModeIsDark: Bool) {
        revertWorkItem?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else {
                return
            }
            guard currentModeIsDark != appliedIsDark else {
                return
            }
            do {
                try self.applyProfile(isDark: currentModeIsDark)
            } catch {
                self.setStatus("Revert failed: \(error.localizedDescription)")
            }
        }

        revertWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: workItem)
    }

    private func isSystemInDarkMode() -> Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func inferredCurrentModeIsDark() -> Bool? {
        guard let currentAsset = assetID(from: wallpaperIndexURL) else {
            return nil
        }

        let lightAsset = assetID(from: lightURL)
        let darkAsset = assetID(from: darkURL)

        if let darkAsset, currentAsset == darkAsset {
            return true
        }
        if let lightAsset, currentAsset == lightAsset {
            return false
        }

        return nil
    }

    private func writeScript() throws {
        try ensureSupportDir()

        let script = """
        #!/bin/zsh
        set -euo pipefail

        LIGHT_PLIST="\(lightURL.path)"
        DARK_PLIST="\(darkURL.path)"
        TARGET_PLIST="$HOME/Library/Application Support/com.apple.wallpaper/Store/Index.plist"
        LOG_PATH="\(logURL.path)"

        mkdir -p "$(dirname "$LOG_PATH")"
        exec >> "$LOG_PATH" 2>&1

        echo "---- $(date) ----"

        read_asset_id() {
          /usr/bin/python3 - "$1" <<'PY'
        import plistlib, sys

        path = sys.argv[1]
        with open(path, "rb") as f:
            data = plistlib.load(f)

        def asset_id_from_choices(choices):
            if not isinstance(choices, list):
                return None
            for choice in choices:
                if not isinstance(choice, dict):
                    continue
                if choice.get("Provider") != "com.apple.wallpaper.choice.aerials":
                    continue
                conf = choice.get("Configuration")
                if isinstance(conf, (bytes, bytearray)):
                    try:
                        return plistlib.loads(conf).get("assetID")
                    except Exception:
                        return None
            return None

        def asset_id_from_path(root, keys):
            cur = root
            for key in keys:
                if not isinstance(cur, dict) or key not in cur:
                    return None
                cur = cur[key]
            return asset_id_from_choices(cur)

        def asset_id_from_any(obj):
            if isinstance(obj, dict):
                if obj.get("Provider") == "com.apple.wallpaper.choice.aerials":
                    conf = obj.get("Configuration")
                    if isinstance(conf, (bytes, bytearray)):
                        try:
                            return plistlib.loads(conf).get("assetID")
                        except Exception:
                            return None
                for value in obj.values():
                    found = asset_id_from_any(value)
                    if found:
                        return found
            elif isinstance(obj, list):
                for value in obj:
                    found = asset_id_from_any(value)
                    if found:
                        return found
            return None

        for keys in (
            ["SystemDefault", "Desktop", "Content", "Choices"],
            ["AllSpacesAndDisplays", "Desktop", "Content", "Choices"],
            ["SystemDefault", "Idle", "Content", "Choices"],
            ["AllSpacesAndDisplays", "Idle", "Content", "Choices"],
        ):
            asset = asset_id_from_path(data, keys)
            if asset:
                print(asset)
                raise SystemExit(0)

        asset = asset_id_from_any(data)
        if asset:
            print(asset)
            raise SystemExit(0)

        raise SystemExit(1)
        PY
        }

        current_mode() {
          local style=""
          if style=$(/usr/bin/defaults read -g AppleInterfaceStyle 2>/dev/null); then
            :
          else
            style=""
          fi

          if [[ "$style" == "Dark" ]]; then
            echo "dark"
          else
            echo "light"
          fi
        }

        apply_mode() {
          if [[ ! -f "$LIGHT_PLIST" || ! -f "$DARK_PLIST" ]]; then
            echo "Profiles missing."
            return 1
          fi

          local mode="$1"
          local source="$LIGHT_PLIST"
          if [[ "$mode" == "dark" ]]; then
            source="$DARK_PLIST"
            echo "Switching to dark profile."
          else
            echo "Switching to light profile."
          fi

          local desired_id=""
          local current_id=""
          desired_id="$(read_asset_id "$source" || true)"
          current_id="$(read_asset_id "$TARGET_PLIST" || true)"

          if [[ -n "$desired_id" && "$desired_id" == "$current_id" ]]; then
            echo "Already applied (assetID match)."
            return 0
          fi

          /usr/bin/killall WallpaperAgent &>/dev/null || true
          /usr/bin/killall WallpaperVideoAgent &>/dev/null || true
          /usr/bin/killall WallpaperPhotoAgent &>/dev/null || true

          /bin/rm -f "$TARGET_PLIST"
          /usr/bin/ditto "$source" "$TARGET_PLIST"

          current_id="$(read_asset_id "$TARGET_PLIST" || true)"
          echo "Target assetID=$current_id"

          /bin/launchctl kickstart -k "gui/$UID/com.apple.wallpaper.agent" &>/dev/null || true
          return 0
        }

        if [[ "${1:-}" == "--watch" ]]; then
          last_mode=""
          while true; do
            mode="$(current_mode)"
            if [[ "$mode" != "$last_mode" ]]; then
              apply_mode "$mode" || true
              last_mode="$mode"
            fi
            sleep 1
          done
        else
          mode="$(current_mode)"
          apply_mode "$mode" || true
        fi
        """

        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
    }

    private func applyProfile(isDark: Bool) throws {
        let sourceURL = isDark ? darkURL : lightURL

        guard fileManager.fileExists(atPath: sourceURL.path) else {
            throw NSError(domain: "Aeriall", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Profile missing."
            ])
        }

        if let desiredAsset = assetID(from: sourceURL),
           let currentAsset = assetID(from: wallpaperIndexURL),
           desiredAsset == currentAsset {
            return
        }

        _ = try runCommand("/usr/bin/killall", ["WallpaperAgent"], allowFailure: true)
        _ = try runCommand("/usr/bin/killall", ["WallpaperVideoAgent"], allowFailure: true)
        _ = try runCommand("/usr/bin/killall", ["WallpaperPhotoAgent"], allowFailure: true)

        _ = try runCommand("/bin/rm", ["-f", wallpaperIndexURL.path], allowFailure: true)
        _ = try runCommand("/usr/bin/ditto", [sourceURL.path, wallpaperIndexURL.path])

        let uid = Int(getuid())
        _ = try runCommand("/bin/launchctl", ["kickstart", "-k", "gui/\(uid)/com.apple.wallpaper.agent"], allowFailure: true)
    }

    private func assetID(from plistURL: URL) -> String? {
        guard fileManager.fileExists(atPath: plistURL.path) else {
            return nil
        }

        do {
            let data = try Data(contentsOf: plistURL)
            let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
            guard let root = plist as? [String: Any] else {
                return nil
            }

            if let asset = assetID(in: root, path: ["SystemDefault", "Desktop", "Content", "Choices"]) {
                return asset
            }
            if let asset = assetID(in: root, path: ["AllSpacesAndDisplays", "Desktop", "Content", "Choices"]) {
                return asset
            }
            if let asset = assetID(in: root, path: ["SystemDefault", "Idle", "Content", "Choices"]) {
                return asset
            }
            if let asset = assetID(in: root, path: ["AllSpacesAndDisplays", "Idle", "Content", "Choices"]) {
                return asset
            }

            return assetID(in: root)
        } catch {
            return nil
        }
    }

    private func assetID(in object: Any) -> String? {
        if let dict = object as? [String: Any] {
            if dict["Provider"] as? String == "com.apple.wallpaper.choice.aerials",
               let configData = dict["Configuration"] as? Data,
               let config = try? PropertyListSerialization.propertyList(from: configData, format: nil) as? [String: Any],
               let assetID = config["assetID"] as? String {
                return assetID
            }
            for value in dict.values {
                if let found = assetID(in: value) {
                    return found
                }
            }
        } else if let array = object as? [Any] {
            for value in array {
                if let found = assetID(in: value) {
                    return found
                }
            }
        }
        return nil
    }

    private func assetID(in root: [String: Any], path: [String]) -> String? {
        guard let choices = choices(at: path, in: root) else {
            return nil
        }
        return assetID(in: choices)
    }

    private func choices(at path: [String], in root: [String: Any]) -> [Any]? {
        var current: Any = root
        for key in path {
            guard let dict = current as? [String: Any],
                  let next = dict[key] else {
                return nil
            }
            current = next
        }
        return current as? [Any]
    }

    private func assetID(in choices: [Any]) -> String? {
        for item in choices {
            guard let choice = item as? [String: Any],
                  let provider = choice["Provider"] as? String,
                  provider == "com.apple.wallpaper.choice.aerials",
                  let configData = choice["Configuration"] as? Data,
                  let config = try? PropertyListSerialization.propertyList(from: configData, format: nil) as? [String: Any],
                  let assetID = config["assetID"] as? String else {
                continue
            }
            return assetID
        }
        return nil
    }

    private func profileName(from profileURL: URL) -> String {
        guard fileManager.fileExists(atPath: profileURL.path),
              let assetID = assetID(from: profileURL) else {
            return "Not set"
        }
        return manifestName(for: assetID) ?? "Unknown Aerial"
    }

    private func manifestName(for assetID: String) -> String? {
        if assetNameCache == nil || assetNameCache?.isEmpty == true {
            assetNameCache = loadAssetNameMap()
        }
        return assetNameCache?[assetID]
    }

    private func loadAssetNameMap() -> [String: String] {
        guard fileManager.fileExists(atPath: manifestURL.path) else {
            return [:]
        }

        let localizedStrings = loadLocalizedStrings()

        do {
            let data = try Data(contentsOf: manifestURL)
            let json = try JSONSerialization.jsonObject(with: data)
            var map: [String: String] = [:]
            collectAssetNames(from: json, localizedStrings: localizedStrings, into: &map)
            return map
        } catch {
            return [:]
        }
    }

    private func loadLocalizedStrings() -> [String: String] {
        guard let stringsURL = localizedStringsURL(),
              fileManager.fileExists(atPath: stringsURL.path) else {
            return [:]
        }

        if let dict = NSDictionary(contentsOf: stringsURL) as? [String: String] {
            return dict
        }

        return [:]
    }

    private func localizedStringsURL() -> URL? {
        guard fileManager.fileExists(atPath: stringsBundleURL.path) else {
            return nil
        }

        let preferred = Locale.preferredLanguages
        var candidates: [String] = []

        for lang in preferred {
            let normalized = lang.replacingOccurrences(of: "-", with: "_")
            candidates.append(normalized)
            let base = normalized.split(separator: "_").first.map(String.init)
            if let base, !candidates.contains(base) {
                candidates.append(base)
            }
        }

        candidates.append("en")

        for candidate in candidates {
            let url = stringsBundleURL
                .appendingPathComponent("\(candidate).lproj")
                .appendingPathComponent("Localizable.nocache.strings")
            if fileManager.fileExists(atPath: url.path) {
                return url
            }
        }

        return nil
    }

    private func collectAssetNames(
        from object: Any,
        localizedStrings: [String: String],
        into map: inout [String: String]
    ) {
        if let dict = object as? [String: Any] {
            if let assetID = dict["id"] as? String,
               isAssetEntry(dict) {
                let nameKey = dict["localizedNameKey"] as? String
                let accessibilityLabel = dict["accessibilityLabel"] as? String
                if let nameKey, let localized = localizedStrings[nameKey] {
                    map[assetID] = localized
                } else if let accessibilityLabel {
                    map[assetID] = accessibilityLabel
                }
            }
            for value in dict.values {
                collectAssetNames(from: value, localizedStrings: localizedStrings, into: &map)
            }
        } else if let array = object as? [Any] {
            for value in array {
                collectAssetNames(from: value, localizedStrings: localizedStrings, into: &map)
            }
        }
    }

    private func isAssetEntry(_ dict: [String: Any]) -> Bool {
        if dict["shotID"] != nil {
            return true
        }
        return dict.keys.contains { $0.hasPrefix("url-") }
    }

    private func writeLaunchAgent() throws {
        let launchAgentsDir = homeURL.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        if !fileManager.fileExists(atPath: launchAgentsDir.path) {
            try fileManager.createDirectory(at: launchAgentsDir, withIntermediateDirectories: true)
        }

        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": ["/bin/zsh", scriptURL.path, "--watch"],
            "RunAtLoad": true,
            "KeepAlive": true,
            "StandardOutPath": supportDir.appendingPathComponent("launchd.out").path,
            "StandardErrorPath": supportDir.appendingPathComponent("launchd.err").path
        ]

        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: launchAgentURL, options: .atomic)
    }

    private func replaceItem(at destination: URL, with source: URL) throws {
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.copyItem(at: source, to: destination)
    }


    private func runCommand(_ path: String, _ arguments: [String], allowFailure: Bool = false) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        try process.run()
        process.waitUntilExit()

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8) ?? ""

        if process.terminationStatus != 0 && !allowFailure {
            let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
            let message = trimmed.isEmpty ? "Command failed." : trimmed
            throw NSError(domain: "Aeriall", code: Int(process.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: message
            ])
        }

        return output
    }

    private func setStatus(_ message: String) {
        statusMessage = message
        statusToken = UUID()
    }
}
