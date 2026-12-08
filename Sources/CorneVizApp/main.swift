import AppKit
import SwiftUI
import Combine
import Carbon
import CorneVizCore

/// Registers global macOS hotkeys (no Accessibility permission needed via Carbon RegisterEventHotKey).
final class GlobalHotkeyManager {
    private var hotKeyRefs: [EventHotKeyRef?] = []
    private var handlerRef: EventHandlerRef?
    private var callbacks: [UInt32: () -> Void] = [:]
    private var nextID: UInt32 = 1

    init() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let userData, let event else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                if status == noErr {
                    let mgr = Unmanaged<GlobalHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                    DispatchQueue.main.async {
                        mgr.callbacks[hotKeyID.id]?()
                    }
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            &handlerRef
        )
    }

    deinit {
        for ref in hotKeyRefs {
            if let ref { UnregisterEventHotKey(ref) }
        }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    func register(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) {
        let id = nextID
        nextID += 1
        callbacks[id] = action
        let hotKeyID = EventHotKeyID(signature: OSType(0x4356495A), id: id) // 'CVIZ'
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        if status == noErr {
            hotKeyRefs.append(ref)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let state = AppState()
    private var panel: FloatingHUDPanel!
    private var statusItem: NSStatusItem!
    private var hotkeys: GlobalHotkeyManager?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        // Create floating HUD panel
        let hostingView = NSHostingView(rootView: HUDView(state: state))
        panel = FloatingHUDPanel(contentView: hostingView)
        updatePanelGeometry()
        syncPanelProperties()
        panel.orderFrontRegardless()

        state.onPanelPreferenceChanged = { [weak self] in
            self?.syncPanelProperties()
        }
        state.onPanelSizeChanged = { [weak self] in
            self?.updatePanelGeometry()
        }

        // Menu bar status item showing active layer live
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateStatusBarTitle()

        state.$activeLayer
            .combineLatest(state.$manualPreviewLayer, state.$connectionStatus)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _, _ in
                self?.updateStatusBarTitle()
            }
            .store(in: &cancellables)

        state.$activeLayer
            .combineLatest(state.$visibilityMode, state.$isHUDVisible, state.$isDemoMode)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _, _, _ in
                self?.syncPanelProperties()
            }
            .store(in: &cancellables)

        state.$vialUnlockState
            .map(\.isLocked)
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updatePanelGeometry()
            }
            .store(in: &cancellables)

        // Global shortcuts:
        // ⌃⌥⌘K -> Toggle HUD visibility
        // ⌃⌥⌘L -> Toggle click-through lock
        let hk = GlobalHotkeyManager()
        let mods = UInt32(controlKey | optionKey | cmdKey)
        hk.register(keyCode: UInt32(kVK_ANSI_K), modifiers: mods) { [weak self] in
            self?.state.isHUDVisible.toggle()
        }
        hk.register(keyCode: UInt32(kVK_ANSI_L), modifiers: mods) { [weak self] in
            self?.state.isClickThrough.toggle()
        }
        self.hotkeys = hk
    }

    func applicationWillTerminate(_ notification: Notification) {
        panel?.savePosition()
        state.hidClient.stop()
    }

    private func updatePanelGeometry() {
        let size = HUDView.preferredPanelSize(
            for: state.visibleKeys,
            scale: state.hudScale,
            showHeader: state.showHeaderBar,
            showUnlockBanner: state.vialUnlockState.isLocked,
            showBackgroundPanel: state.showBackgroundPanel
        )
        panel.updateSize(size)
    }

    private func syncPanelProperties() {
        let shouldShow = state.effectivePanelOpacity > 0.01
        panel.ignoresMouseEvents = state.isClickThrough || !shouldShow
        if state.isHUDVisible {
            if !panel.isVisible {
                panel.orderFrontRegardless()
            }
        } else {
            panel.orderOut(nil)
        }
    }

    private func updateStatusBarTitle() {
        guard let button = statusItem.button else { return }
        let layer = state.displayedLayer
        let suffix: String
        switch state.connectionStatus {
        case .connected: suffix = "L\(layer)"
        case .paused: suffix = "⏸"
        case .error: suffix = "!"
        default: suffix = "L\(layer)"
        }
        button.title = "⌨ \(suffix)"
    }

    // MARK: - Dynamic Menu Bar Construction

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        // Status header
        let statusText: String
        switch state.connectionStatus {
        case .connected(let name, let proto): statusText = "● \(name) (\(proto))"
        case .connecting(let name): statusText = "◌ Connecting to \(name)…"
        case .paused: statusText = "⏸ HID Paused (safe to open Vial/VIA)"
        case .error(let msg): statusText = "⚠ \(msg)"
        case .disconnected: statusText = "○ Waiting for Corne v4 (Demo Mode)"
        }
        let headerItem = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)

        menu.addItem(.separator())

        // Visibility toggles
        let toggleHUD = NSMenuItem(
            title: state.isHUDVisible ? "Hide HUD  (⌃⌥⌘K)" : "Show HUD  (⌃⌥⌘K)",
            action: #selector(toggleHUDAction),
            keyEquivalent: ""
        )
        toggleHUD.target = self
        menu.addItem(toggleHUD)

        let clickThrough = NSMenuItem(
            title: "Click-Through Mode  (⌃⌥⌘L)",
            action: #selector(toggleClickThroughAction),
            keyEquivalent: ""
        )
        clickThrough.state = state.isClickThrough ? .on : .off
        clickThrough.target = self
        menu.addItem(clickThrough)

        let showHeader = NSMenuItem(
            title: "Show Compact Header Pill",
            action: #selector(toggleShowHeaderAction),
            keyEquivalent: ""
        )
        showHeader.state = state.showHeaderBar ? .on : .off
        showHeader.target = self
        menu.addItem(showHeader)

        let solidBg = NSMenuItem(
            title: "Solid Background Panel",
            action: #selector(toggleBackgroundPanelAction),
            keyEquivalent: ""
        )
        solidBg.state = state.showBackgroundPanel ? .on : .off
        solidBg.target = self
        menu.addItem(solidBg)

        // Visibility Behavior submenu
        let visMenu = NSMenu()
        for mode in HUDVisibilityMode.allCases {
            let item = NSMenuItem(title: mode.displayName, action: #selector(selectVisibilityMode(_:)), keyEquivalent: "")
            item.representedObject = mode.rawValue
            item.state = (state.visibilityMode == mode) ? .on : .off
            item.target = self
            visMenu.addItem(item)
        }
        let visParent = NSMenuItem(title: "Base Layer Behavior", action: nil, keyEquivalent: "")
        visParent.submenu = visMenu
        menu.addItem(visParent)

        // Scale submenu
        let scaleMenu = NSMenu()
        for pct in [75, 85, 100, 115, 130] {
            let item = NSMenuItem(title: "\(pct)%", action: #selector(selectScale(_:)), keyEquivalent: "")
            item.tag = pct
            item.state = abs(state.hudScale * 100 - Double(pct)) < 2 ? .on : .off
            item.target = self
            scaleMenu.addItem(item)
        }
        let scaleParent = NSMenuItem(title: "HUD Scale", action: nil, keyEquivalent: "")
        scaleParent.submenu = scaleMenu
        menu.addItem(scaleParent)

        // Opacity submenu
        let opacityMenu = NSMenu()
        for pct in [60, 75, 85, 92, 100] {
            let item = NSMenuItem(title: "\(pct)%", action: #selector(selectOpacity(_:)), keyEquivalent: "")
            item.tag = pct
            item.state = abs(state.hudOpacity * 100 - Double(pct)) < 2 ? .on : .off
            item.target = self
            opacityMenu.addItem(item)
        }
        let opacityParent = NSMenuItem(title: "HUD Opacity", action: nil, keyEquivalent: "")
        opacityParent.submenu = opacityMenu
        menu.addItem(opacityParent)

        menu.addItem(.separator())

        // Preview Layer submenu
        let layerMenu = NSMenu()
        let liveItem = NSMenuItem(title: "Follow Live Keyboard", action: #selector(clearPreviewLayer), keyEquivalent: "")
        liveItem.state = (state.manualPreviewLayer == nil) ? .on : .off
        liveItem.target = self
        layerMenu.addItem(liveItem)
        layerMenu.addItem(.separator())
        for i in 0..<max(1, state.layerCount) {
            let item = NSMenuItem(title: "Layer \(i): \(state.layerName(for: i))", action: #selector(previewLayerAction(_:)), keyEquivalent: "")
            item.tag = i
            item.state = (state.manualPreviewLayer == i) ? .on : .off
            item.target = self
            layerMenu.addItem(item)
        }
        let layerParent = NSMenuItem(title: "Preview Layer", action: nil, keyEquivalent: "")
        layerParent.submenu = layerMenu
        menu.addItem(layerParent)

        let resetLayer = NSMenuItem(title: "Reset Active Layer to Base", action: #selector(resetLayerAction), keyEquivalent: "")
        resetLayer.target = self
        menu.addItem(resetLayer)

        menu.addItem(.separator())

        // Keyboard / Firmware Options submenu
        let kbMenu = NSMenu()
        for preset in LayoutPreset.allCases {
            let item = NSMenuItem(title: preset.displayName, action: #selector(selectPreset(_:)), keyEquivalent: "")
            item.representedObject = preset.rawValue
            item.state = (state.selectedPreset == preset) ? .on : .off
            item.target = self
            kbMenu.addItem(item)
        }
        kbMenu.addItem(.separator())

        let hideExtras = NSMenuItem(title: "Hide Unmapped Extra Keys", action: #selector(toggleHideExtras), keyEquivalent: "")
        hideExtras.state = state.hideUnusedExtraKeys ? .on : .off
        hideExtras.target = self
        kbMenu.addItem(hideExtras)

        let mirrorRight = NSMenuItem(title: "Mirror Right-Half Columns", action: #selector(toggleMirrorRight), keyEquivalent: "")
        mirrorRight.state = state.mirrorRightHalf ? .on : .off
        mirrorRight.target = self
        kbMenu.addItem(mirrorRight)

        let triLayer = NSMenuItem(title: "Corne Tri-Layer (L1 + L2 → L3)", action: #selector(toggleTriLayer), keyEquivalent: "")
        triLayer.state = state.triLayerEnabled ? .on : .off
        triLayer.target = self
        kbMenu.addItem(triLayer)

        kbMenu.addItem(.separator())
        for ver in KeycodeVersion.allCases {
            let item = NSMenuItem(title: "Keycodes: \(ver.displayName)", action: #selector(selectKeycodeVersion(_:)), keyEquivalent: "")
            item.representedObject = ver.rawValue
            item.state = (state.keycodeVersionOverride == ver) ? .on : .off
            item.target = self
            kbMenu.addItem(item)
        }

        let kbParent = NSMenuItem(title: "Corne Layout & Options", action: nil, keyEquivalent: "")
        kbParent.submenu = kbMenu
        menu.addItem(kbParent)

        // HID & Import Controls
        let importItem = NSMenuItem(title: "Import Vial (.vil) or VIA (.json)…", action: #selector(importFileAction), keyEquivalent: "")
        importItem.target = self
        menu.addItem(importItem)

        let reloadItem = NSMenuItem(title: "Reload Keymap from Keyboard", action: #selector(reloadKeymapAction), keyEquivalent: "")
        reloadItem.target = self
        menu.addItem(reloadItem)

        if state.vialUnlockState.isLocked {
            if state.vialUnlockState.isUnlocking {
                let cancelUnlockItem = NSMenuItem(title: "Cancel Vial Unlock (Restore Typing)", action: #selector(cancelVialUnlockAction), keyEquivalent: "")
                cancelUnlockItem.target = self
                menu.addItem(cancelUnlockItem)
            } else {
                let unlockItem = NSMenuItem(title: "Unlock Vial Matrix (Live Layers)", action: #selector(startVialUnlockAction), keyEquivalent: "")
                unlockItem.target = self
                menu.addItem(unlockItem)
            }
        }

        if case .paused = state.connectionStatus {
            let resumeItem = NSMenuItem(title: "Resume HID Connection", action: #selector(resumeHIDAction), keyEquivalent: "")
            resumeItem.target = self
            menu.addItem(resumeItem)
        } else {
            let pauseItem = NSMenuItem(title: "Pause HID (for Vial/VIA App)", action: #selector(pauseHIDAction), keyEquivalent: "")
            pauseItem.target = self
            menu.addItem(pauseItem)
        }

        let centerItem = NSMenuItem(title: "Center HUD at Bottom", action: #selector(centerHUDAction), keyEquivalent: "")
        centerItem.target = self
        menu.addItem(centerItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit CorneViz", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Actions

    @objc private func toggleHUDAction() { state.isHUDVisible.toggle() }
    @objc private func toggleClickThroughAction() { state.isClickThrough.toggle() }
    @objc private func toggleShowHeaderAction() { state.showHeaderBar.toggle() }
    @objc private func toggleBackgroundPanelAction() { state.showBackgroundPanel.toggle() }
    @objc private func clearPreviewLayer() { state.manualPreviewLayer = nil }
    @objc private func resetLayerAction() { state.resetLayerState() }
    @objc private func toggleHideExtras() { state.hideUnusedExtraKeys.toggle() }
    @objc private func toggleMirrorRight() { state.mirrorRightHalf.toggle() }
    @objc private func toggleTriLayer() { state.triLayerEnabled.toggle() }
    @objc private func reloadKeymapAction() { state.hidClient.reloadKeymap() }
    @objc private func startVialUnlockAction() { state.hidClient.startVialUnlock() }
    @objc private func cancelVialUnlockAction() { state.hidClient.cancelVialUnlock() }
    @objc private func pauseHIDAction() { state.hidClient.pause() }
    @objc private func resumeHIDAction() { state.hidClient.resume() }
    @objc private func centerHUDAction() { panel.centerAtBottom() }
    @objc private func quitAction() { NSApp.terminate(nil) }

    @objc private func previewLayerAction(_ sender: NSMenuItem) {
        state.manualPreviewLayer = sender.tag
    }

    @objc private func selectVisibilityMode(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let mode = HUDVisibilityMode(rawValue: raw) {
            state.visibilityMode = mode
        }
    }

    @objc private func selectScale(_ sender: NSMenuItem) {
        state.hudScale = Double(sender.tag) / 100.0
    }

    @objc private func selectOpacity(_ sender: NSMenuItem) {
        state.hudOpacity = Double(sender.tag) / 100.0
    }

    @objc private func selectPreset(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let preset = LayoutPreset(rawValue: raw) {
            state.selectedPreset = preset
        }
    }

    @objc private func selectKeycodeVersion(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let ver = KeycodeVersion(rawValue: raw) {
            state.keycodeVersionOverride = ver
        }
    }

    @objc private func importFileAction() {
        let openPanel = NSOpenPanel()
        openPanel.title = "Choose a Vial (.vil) keymap or VIA/Vial (.json) layout"
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = false
        openPanel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        if openPanel.runModal() == .OK, let url = openPanel.url {
            state.importFile(url: url)
        }
    }
}

// Entry point
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
