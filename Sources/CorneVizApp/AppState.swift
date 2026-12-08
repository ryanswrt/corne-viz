import Foundation
import Combine
import SwiftUI
import CorneVizCore

public enum HUDVisibilityMode: String, CaseIterable, Codable {
    case alwaysVisible = "always"
    case dimOnBase = "dim_base"
    case activeLayersOnly = "active_only"

    public var displayName: String {
        switch self {
        case .alwaysVisible: return "Always Visible"
        case .dimOnBase: return "Dim on Base Layer"
        case .activeLayersOnly: return "Auto-Hide on Base Layer"
        }
    }
}

/// Central observable state driving the floating Corne HUD and menu bar controls.
public final class AppState: ObservableObject {
    // Keyboard & Layer State
    @Published public var connectionStatus: HIDConnectionStatus = .disconnected
    @Published public var layout: KeyboardLayout = CorneLayouts.corneV4Standard(includeExtras: true)
    @Published public var isDemoMode: Bool = true
    @Published public var activeLayer: Int = 0
    @Published public var activeLayers: [Int] = [0]
    @Published public var manualPreviewLayer: Int? = nil
    @Published public var pressedPositions: Set<MatrixPos> = []
    @Published public var isShiftActive: Bool = false
    @Published public var layerCount: Int = 4
    @Published public var detectedKeycodeVersion: KeycodeVersion = .modernV6
    @Published public var lastLoadedNotice: String? = nil
    @Published public var vialUnlockState: VialUnlockState = .unlocked

    // User Preferences (persisted in UserDefaults)
    @Published public var isHUDVisible: Bool = true {
        didSet { onPanelPreferenceChanged?() }
    }
    @Published public var isClickThrough: Bool {
        didSet {
            UserDefaults.standard.set(isClickThrough, forKey: "hud.clickThrough")
            onPanelPreferenceChanged?()
        }
    }
    @Published public var visibilityMode: HUDVisibilityMode {
        didSet {
            UserDefaults.standard.set(visibilityMode.rawValue, forKey: "hud.visibilityMode")
            onPanelPreferenceChanged?()
        }
    }
    @Published public var hudOpacity: Double {
        didSet {
            UserDefaults.standard.set(hudOpacity, forKey: "hud.opacity")
        }
    }
    @Published public var hudScale: Double {
        didSet {
            UserDefaults.standard.set(hudScale, forKey: "hud.scale")
            onPanelSizeChanged?()
        }
    }
    @Published public var selectedPreset: LayoutPreset {
        didSet {
            UserDefaults.standard.set(selectedPreset.rawValue, forKey: "hud.preset")
            applyPresetIfNeeded()
        }
    }
    @Published public var mirrorRightHalf: Bool {
        didSet {
            UserDefaults.standard.set(mirrorRightHalf, forKey: "hud.mirrorRight")
            refreshLayoutTransform()
        }
    }
    @Published public var hideUnusedExtraKeys: Bool {
        didSet {
            UserDefaults.standard.set(hideUnusedExtraKeys, forKey: "hud.hideUnusedExtras")
            onPanelSizeChanged?()
        }
    }
    @Published public var showHeaderBar: Bool {
        didSet {
            UserDefaults.standard.set(showHeaderBar, forKey: "hud.showHeaderBar")
            onPanelSizeChanged?()
        }
    }
    @Published public var showBackgroundPanel: Bool {
        didSet {
            UserDefaults.standard.set(showBackgroundPanel, forKey: "hud.showBackgroundPanel")
            onPanelSizeChanged?()
        }
    }
    @Published public var triLayerEnabled: Bool {
        didSet {
            UserDefaults.standard.set(triLayerEnabled, forKey: "hud.triLayer")
            tracker.triLayerEnabled = triLayerEnabled
            syncFromTracker()
        }
    }
    @Published public var keycodeVersionOverride: KeycodeVersion {
        didSet {
            UserDefaults.standard.set(keycodeVersionOverride.rawValue, forKey: "hud.keycodeVersion")
            tracker.keycodeVersion = effectiveKeycodeVersion
            objectWillChange.send()
        }
    }
    @Published public var layerNames: [String] {
        didSet {
            UserDefaults.standard.set(layerNames, forKey: "hud.layerNames")
        }
    }

    public var onPanelPreferenceChanged: (() -> Void)?
    public var onPanelSizeChanged: (() -> Void)?

    public let tracker = LayerTracker()
    public let hidClient = HIDKeyboardClient()

    private var baseLayoutBeforeMirror: KeyboardLayout
    private var firmwareProvidedLayout: KeyboardLayout?

    public init() {
        let defaults = UserDefaults.standard
        self.isClickThrough = defaults.object(forKey: "hud.clickThrough") as? Bool ?? false
        self.visibilityMode = HUDVisibilityMode(rawValue: defaults.string(forKey: "hud.visibilityMode") ?? "") ?? .alwaysVisible
        self.hudOpacity = defaults.object(forKey: "hud.opacity") as? Double ?? 0.92
        self.hudScale = defaults.object(forKey: "hud.scale") as? Double ?? 1.0
        let preset = LayoutPreset(rawValue: defaults.string(forKey: "hud.preset") ?? "") ?? .corneV4Standard46
        let mirror = defaults.object(forKey: "hud.mirrorRight") as? Bool ?? false
        self.selectedPreset = preset
        self.mirrorRightHalf = mirror
        self.hideUnusedExtraKeys = defaults.object(forKey: "hud.hideUnusedExtras") as? Bool ?? true
        self.showHeaderBar = defaults.object(forKey: "hud.showHeaderBar") as? Bool ?? true
        self.showBackgroundPanel = defaults.object(forKey: "hud.showBackgroundPanel") as? Bool ?? false
        self.triLayerEnabled = defaults.object(forKey: "hud.triLayer") as? Bool ?? true
        self.keycodeVersionOverride = KeycodeVersion(rawValue: defaults.string(forKey: "hud.keycodeVersion") ?? "") ?? .auto
        self.layerNames = defaults.stringArray(forKey: "hud.layerNames") ?? ["Base", "Lower", "Raise", "Adjust", "Layer 4", "Layer 5", "Layer 6", "Layer 7"]

        let initialLayout = preset.buildLayout()
        self.baseLayoutBeforeMirror = initialLayout
        self.layout = mirror ? initialLayout.withMirroredRightHalfCols() : initialLayout

        tracker.triLayerEnabled = triLayerEnabled
        tracker.loadKeymap(CorneLayouts.demoKeymap(), version: .modernV6)
        layerCount = tracker.layerCount

        wireHIDClient()
    }

    public var effectiveKeycodeVersion: KeycodeVersion {
        keycodeVersionOverride == .auto ? detectedKeycodeVersion : keycodeVersionOverride
    }

    /// Layer currently displayed on the HUD (manual preview overrides live layer).
    public var displayedLayer: Int {
        manualPreviewLayer ?? activeLayer
    }

    /// Effective opacity accounting for base-layer auto-hide / dim preference.
    public var effectivePanelOpacity: Double {
        guard isHUDVisible else { return 0.0 }
        let onBase = (displayedLayer == tracker.defaultLayer) && (manualPreviewLayer == nil)
        switch visibilityMode {
        case .alwaysVisible:
            return hudOpacity
        case .dimOnBase:
            return onBase ? min(hudOpacity, 0.28) : hudOpacity
        case .activeLayersOnly:
            // Keep visible while in demo mode so user can see the window before plugging in
            if isDemoMode { return hudOpacity }
            return onBase ? 0.0 : hudOpacity
        }
    }

    public func layerName(for index: Int) -> String {
        if index >= 0 && index < layerNames.count {
            return layerNames[index]
        }
        return "Layer \(index)"
    }

    public func resolveKey(at pos: MatrixPos) -> ResolvedKey {
        tracker.resolveKey(at: pos, displayLayer: displayedLayer)
    }

    /// Filters out unmapped (`KC_NO` on every layer) extra keys if `hideUnusedExtraKeys` is enabled.
    public var visibleKeys: [PhysicalKey] {
        guard hideUnusedExtraKeys else { return layout.keys }
        return layout.keys.filter { key in
            guard key.isExtra else { return true }
            for l in 0..<tracker.layerCount {
                let code = tracker.rawKeycode(layer: l, pos: key.matrix)
                if code != 0x0000 && code != 0x0001 {
                    return true
                }
            }
            return false
        }
    }

    // MARK: - HID Wiring

    private func wireHIDClient() {
        hidClient.fallbackRows = baseLayoutBeforeMirror.rows
        hidClient.fallbackCols = baseLayoutBeforeMirror.cols

        hidClient.onStatusChange = { [weak self] status in
            guard let self else { return }
            self.connectionStatus = status
            if case .disconnected = status {
                // Keep last loaded keymap visible, just clear held switches
                self.vialUnlockState = .unlocked
                self.tracker.resetState()
                self.syncFromTracker()
            }
        }

        hidClient.onVialUnlockStateChange = { [weak self] unlockState in
            self?.vialUnlockState = unlockState
        }

        hidClient.onKeyboardLoaded = { [weak self] snapshot in
            guard let self else { return }
            self.isDemoMode = false
            self.detectedKeycodeVersion = snapshot.detectedKeycodeVersion
            self.firmwareProvidedLayout = snapshot.layout

            if let fwLayout = snapshot.layout {
                self.baseLayoutBeforeMirror = fwLayout
                self.layout = self.mirrorRightHalf ? fwLayout.withMirroredRightHalfCols() : fwLayout
            } else {
                self.applyPresetIfNeeded()
            }

            let ver = self.effectiveKeycodeVersion
            self.tracker.loadKeymap(snapshot.keymap, version: ver)
            self.layerCount = self.tracker.layerCount
            self.manualPreviewLayer = nil
            self.syncFromTracker()
            self.onPanelSizeChanged?()
        }

        hidClient.onMatrixUpdate = { [weak self] pressed in
            guard let self else { return }
            if !pressed.isEmpty && self.manualPreviewLayer != nil {
                // Return to live tracking automatically as soon as the user types
                self.manualPreviewLayer = nil
            }
            self.tracker.updateMatrix(pressed)
            self.syncFromTracker()
        }

        hidClient.onFirmwareLayerPush = { [weak self] layer in
            guard let self else { return }
            self.tracker.applyFirmwarePushedLayer(layer)
            self.syncFromTracker()
        }

        hidClient.start()
    }

    private func syncFromTracker() {
        let newActive = tracker.activeLayer
        let newStack = tracker.activeLayers
        let newPressed = tracker.pressedPositions
        let newShift = tracker.isShiftActive

        if activeLayer != newActive { activeLayer = newActive }
        if activeLayers != newStack { activeLayers = newStack }
        if pressedPositions != newPressed { pressedPositions = newPressed }
        if isShiftActive != newShift { isShiftActive = newShift }
    }

    // MARK: - Layout & File Imports

    private func applyPresetIfNeeded() {
        guard firmwareProvidedLayout == nil else { return }
        let presetLayout = selectedPreset.buildLayout()
        baseLayoutBeforeMirror = presetLayout
        hidClient.fallbackRows = presetLayout.rows
        hidClient.fallbackCols = presetLayout.cols
        refreshLayoutTransform()
    }

    private func refreshLayoutTransform() {
        layout = mirrorRightHalf ? baseLayoutBeforeMirror.withMirroredRightHalfCols() : baseLayoutBeforeMirror
        onPanelSizeChanged?()
    }

    /// Imports either a Vial `.vil` keymap backup OR a VIA/Vial keyboard definition `.json`.
    public func importFile(url: URL) {
        do {
            let data = try Data(contentsOf: url)
            if url.pathExtension.lowercased() == "vil" {
                let km = try KeyboardDefinitionParser.parseVilKeymap(data)
                isDemoMode = false
                detectedKeycodeVersion = .modernV6
                tracker.loadKeymap(km, version: effectiveKeycodeVersion)
                layerCount = tracker.layerCount
                manualPreviewLayer = nil
                syncFromTracker()
                lastLoadedNotice = "Loaded \(url.lastPathComponent) (\(km.count) layers)"
            } else {
                // Try VIA/Vial definition first, then .vil format
                if let parsed = try? KeyboardDefinitionParser.parseVIAOrVialDefinition(data) {
                    firmwareProvidedLayout = parsed
                    baseLayoutBeforeMirror = parsed
                    hidClient.fallbackRows = parsed.rows
                    hidClient.fallbackCols = parsed.cols
                    refreshLayoutTransform()
                    lastLoadedNotice = "Loaded layout: \(parsed.name)"
                    hidClient.reloadKeymap()
                } else {
                    let km = try KeyboardDefinitionParser.parseVilKeymap(data)
                    isDemoMode = false
                    detectedKeycodeVersion = .modernV6
                    tracker.loadKeymap(km, version: effectiveKeycodeVersion)
                    layerCount = tracker.layerCount
                    syncFromTracker()
                    lastLoadedNotice = "Loaded keymap: \(url.lastPathComponent)"
                }
            }
        } catch {
            lastLoadedNotice = "Import failed: \(error.localizedDescription)"
        }
    }

    public func togglePreviewLayer(_ layer: Int) {
        if manualPreviewLayer == layer {
            manualPreviewLayer = nil
        } else {
            manualPreviewLayer = layer
        }
    }

    public func resetLayerState() {
        manualPreviewLayer = nil
        tracker.resetState()
        syncFromTracker()
    }
}
