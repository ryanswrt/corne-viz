import SwiftUI
import AppKit
import CorneVizCore

/// Translucent macOS HUD backdrop using `NSVisualEffectView`.
struct VisualEffectBackdrop: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

/// Palette per layer index so your peripheral vision immediately recognizes which layer is active.
enum LayerTheme {
    static func accent(for layer: Int) -> Color {
        switch layer % 8 {
        case 0: return Color(red: 0.45, green: 0.68, blue: 1.00) // Base: Crisp Sky
        case 1: return Color(red: 0.25, green: 0.85, blue: 0.65) // Layer 1 (Lower): Emerald
        case 2: return Color(red: 0.72, green: 0.48, blue: 1.00) // Layer 2 (Raise): Violet
        case 3: return Color(red: 1.00, green: 0.68, blue: 0.28) // Layer 3 (Adjust): Amber
        case 4: return Color(red: 1.00, green: 0.42, blue: 0.62) // Layer 4: Rose
        case 5: return Color(red: 0.28, green: 0.82, blue: 0.96) // Layer 5: Cyan
        case 6: return Color(red: 0.96, green: 0.82, blue: 0.30) // Layer 6: Gold
        default: return Color(red: 0.62, green: 0.74, blue: 0.88)
        }
    }

    static func categoryTint(for category: KeyCategory) -> Color {
        switch category {
        case .alpha: return .white
        case .number: return Color(red: 0.56, green: 0.82, blue: 1.0)
        case .symbol: return Color(red: 0.48, green: 0.92, blue: 0.95)
        case .navigation: return Color(red: 0.48, green: 0.94, blue: 0.70)
        case .modifier: return Color(red: 1.0, green: 0.78, blue: 0.42)
        case .layer: return Color(red: 0.80, green: 0.62, blue: 1.0)
        case .function: return Color(red: 1.0, green: 0.62, blue: 0.78)
        case .media: return Color(red: 1.0, green: 0.58, blue: 0.52)
        case .system: return Color(red: 1.0, green: 0.45, blue: 0.45)
        case .custom: return Color(red: 0.92, green: 0.76, blue: 1.0)
        case .transparent: return Color.white.opacity(0.35)
        case .none: return Color.white.opacity(0.18)
        }
    }
}

/// Main floating HUD view rendering the header bar and split ergonomic Corne layout.
public struct HUDView: View {
    @ObservedObject var state: AppState

    public static func preferredPanelSize(for layout: KeyboardLayout, scale: Double, showUnlockBanner: Bool = false) -> NSSize {
        let unit = 44.0 * scale
        let b = layout.bounds
        let kbW = (b.maxX - b.minX) * unit
        let kbH = (b.maxY - b.minY) * unit
        let padX = 28.0 * scale
        let headerH = 38.0 * scale
        let bannerH = showUnlockBanner ? 34.0 * scale : 0.0
        let padBottom = 18.0 * scale
        let width = max(520.0 * scale, kbW + padX * 2)
        let height = kbH + headerH + bannerH + padBottom + 14.0 * scale
        return NSSize(width: ceil(width), height: ceil(height))
    }

    public init(state: AppState) {
        self.state = state
    }

    private var activeAccent: Color {
        LayerTheme.accent(for: state.displayedLayer)
    }

    public var body: some View {
        let unit = 44.0 * state.hudScale
        let keys = state.visibleKeys
        let bounds = state.layout.bounds
        let canvasW = (bounds.maxX - bounds.minX) * unit
        let canvasH = (bounds.maxY - bounds.minY) * unit

        VStack(spacing: 10 * state.hudScale) {
            headerBar

            if state.vialUnlockState.isLocked {
                vialUnlockBanner
            }

            ZStack(alignment: .topLeading) {
                ForEach(keys) { key in
                    let resolved = state.resolveKey(at: key.matrix)
                    let isUnlockKey = state.vialUnlockState.isLocked && state.vialUnlockState.unlockKeys.contains(key.matrix)
                    KeycapView(
                        key: key,
                        resolved: resolved,
                        unit: unit,
                        scale: state.hudScale,
                        layerAccent: activeAccent,
                        isBaseLayer: state.displayedLayer == state.tracker.defaultLayer,
                        isVialUnlockHighlight: isUnlockKey
                    )
                    .position(
                        x: (key.x - bounds.minX + key.width / 2.0) * unit,
                        y: (key.y - bounds.minY + key.height / 2.0) * unit
                    )
                    .rotationEffect(
                        .degrees(key.rotation),
                        anchor: UnitPoint(
                            x: ((key.rx - bounds.minX) * unit) / max(1, canvasW),
                            y: ((key.ry - bounds.minY) * unit) / max(1, canvasH)
                        )
                    )
                }
            }
            .frame(width: canvasW, height: canvasH, alignment: .topLeading)
        }
        .padding(.horizontal, 16 * state.hudScale)
        .padding(.top, 10 * state.hudScale)
        .padding(.bottom, 14 * state.hudScale)
        .background(
            ZStack {
                VisualEffectBackdrop(material: .hudWindow, blendingMode: .behindWindow)
                Color.black.opacity(0.45)
                LinearGradient(
                    colors: [activeAccent.opacity(0.14), Color.clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 16 * state.hudScale, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16 * state.hudScale, style: .continuous)
                .strokeBorder(activeAccent.opacity(0.42), lineWidth: 1.2)
        )
        .opacity(state.effectivePanelOpacity)
        .animation(.easeOut(duration: 0.12), value: state.displayedLayer)
        .animation(.easeOut(duration: 0.14), value: state.effectivePanelOpacity)
    }

    // MARK: - Vial Unlock Banner

    private var vialUnlockBanner: some View {
        let progress = max(0.0, min(1.0, 1.0 - Double(state.vialUnlockState.countdown) / 50.0))
        return HStack(spacing: 8 * state.hudScale) {
            Image(systemName: "key.fill")
                .font(.system(size: 10.5 * state.hudScale, weight: .bold))
                .foregroundColor(.black)

            if state.vialUnlockState.isUnlocking {
                Text("Hold highlighted amber keys (\(state.vialUnlockState.countdown))")
                    .font(.system(size: 10.5 * state.hudScale, weight: .semibold, design: .rounded))
                    .foregroundColor(.black)

                // Smooth hold progress bar
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.black.opacity(0.2))
                        Capsule()
                            .fill(Color.black.opacity(0.82))
                            .frame(width: max(4, geo.size.width * progress))
                    }
                }
                .frame(width: 72 * state.hudScale, height: 6 * state.hudScale)

                Spacer(minLength: 4)

                Button("Cancel") {
                    state.hidClient.cancelVialUnlock()
                }
                .font(.system(size: 10 * state.hudScale, weight: .bold, design: .rounded))
                .padding(.horizontal, 8 * state.hudScale)
                .padding(.vertical, 3 * state.hudScale)
                .background(Color.black.opacity(0.82))
                .foregroundColor(.white)
                .clipShape(Capsule())
                .buttonStyle(.plain)
                .help("Cancel unlock and restore normal typing immediately")
            } else {
                Text("Vial locked — unlock once per plug-in for live layer tracking")
                    .font(.system(size: 10.5 * state.hudScale, weight: .semibold, design: .rounded))
                    .foregroundColor(.black)
                Spacer(minLength: 4)
                Button("Unlock Now") {
                    state.hidClient.startVialUnlock()
                }
                .font(.system(size: 10 * state.hudScale, weight: .bold, design: .rounded))
                .padding(.horizontal, 8 * state.hudScale)
                .padding(.vertical, 3 * state.hudScale)
                .background(Color.black.opacity(0.85))
                .foregroundColor(.white)
                .clipShape(Capsule())
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10 * state.hudScale)
        .padding(.vertical, 5 * state.hudScale)
        .background(Color(red: 1.0, green: 0.76, blue: 0.25))
        .clipShape(RoundedRectangle(cornerRadius: 8 * state.hudScale, style: .continuous))
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: 10 * state.hudScale) {
            // Connection indicator + device label
            HStack(spacing: 6 * state.hudScale) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 7 * state.hudScale, height: 7 * state.hudScale)
                    .shadow(color: statusDotColor.opacity(0.8), radius: 3)

                Text(statusTitle)
                    .font(.system(size: 11 * state.hudScale, weight: .semibold, design: .rounded))
                    .foregroundColor(.white.opacity(0.86))
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            // Interactive layer pills
            HStack(spacing: 4 * state.hudScale) {
                ForEach(0..<max(1, state.layerCount), id: \.self) { idx in
                    layerPill(index: idx)
                }
            }

            Spacer(minLength: 6)

            // Compact action icons (only interactive when not click-through)
            HStack(spacing: 6 * state.hudScale) {
                if state.isShiftActive {
                    Text("⇧ SHIFT")
                        .font(.system(size: 9 * state.hudScale, weight: .bold, design: .monospaced))
                        .foregroundColor(.black)
                        .padding(.horizontal, 5.5 * state.hudScale)
                        .padding(.vertical, 2 * state.hudScale)
                        .background(Color(red: 1.0, green: 0.78, blue: 0.42))
                        .clipShape(Capsule())
                }

                if state.manualPreviewLayer != nil {
                    Text("PREVIEW")
                        .font(.system(size: 9 * state.hudScale, weight: .bold, design: .monospaced))
                        .foregroundColor(.black)
                        .padding(.horizontal, 5 * state.hudScale)
                        .padding(.vertical, 2 * state.hudScale)
                        .background(activeAccent)
                        .clipShape(Capsule())
                }

                Button {
                    state.isClickThrough.toggle()
                } label: {
                    Image(systemName: state.isClickThrough ? "lock.fill" : "lock.open")
                        .font(.system(size: 11 * state.hudScale, weight: .semibold))
                        .foregroundColor(state.isClickThrough ? activeAccent : .white.opacity(0.65))
                        .frame(width: 22 * state.hudScale, height: 22 * state.hudScale)
                        .background(Color.white.opacity(0.08))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help(state.isClickThrough ? "Click-through ON (unlock in menu bar or ⌃⌥⌘L)" : "Enable Click-Through Mode (⌃⌥⌘L)")

                Button {
                    state.hidClient.reloadKeymap()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5 * state.hudScale, weight: .semibold))
                        .foregroundColor(.white.opacity(0.65))
                        .frame(width: 22 * state.hudScale, height: 22 * state.hudScale)
                        .background(Color.white.opacity(0.08))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Reload live keymap from Corne v4")
            }
        }
    }

    private func layerPill(index: Int) -> some View {
        let isDisplayed = (state.displayedLayer == index)
        let isLiveInStack = state.activeLayers.contains(index) && index != state.tracker.defaultLayer
        let accent = LayerTheme.accent(for: index)

        return Button {
            state.togglePreviewLayer(index)
        } label: {
            HStack(spacing: 4 * state.hudScale) {
                Text("\(index)")
                    .font(.system(size: 10 * state.hudScale, weight: .bold, design: .monospaced))
                Text(state.layerName(for: index))
                    .font(.system(size: 10.5 * state.hudScale, weight: isDisplayed ? .bold : .medium, design: .rounded))
            }
            .padding(.horizontal, 7 * state.hudScale)
            .padding(.vertical, 3 * state.hudScale)
            .foregroundColor(isDisplayed ? .black : (isLiveInStack ? accent : .white.opacity(0.65)))
            .background(
                Capsule()
                    .fill(isDisplayed ? accent : (isLiveInStack ? accent.opacity(0.22) : Color.white.opacity(0.07)))
            )
            .overlay(
                Capsule()
                    .strokeBorder(isDisplayed ? accent : (isLiveInStack ? accent.opacity(0.6) : Color.clear), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .help("Click to preview Layer \(index) (\(state.layerName(for: index)))")
    }

    private var statusDotColor: Color {
        switch state.connectionStatus {
        case .connected: return Color(red: 0.25, green: 0.92, blue: 0.55)
        case .connecting: return Color.yellow
        case .paused: return Color.orange
        case .error: return Color.red
        case .disconnected: return state.isDemoMode ? Color.orange.opacity(0.9) : Color.gray
        }
    }

    private var statusTitle: String {
        switch state.connectionStatus {
        case .connected(let name, let proto):
            return "\(name) • \(proto)"
        case .connecting(let name):
            return "Connecting to \(name)…"
        case .paused:
            return "HID Paused (Vial/VIA safe)"
        case .error(let msg):
            return msg
        case .disconnected:
            if let notice = state.lastLoadedNotice {
                return notice
            }
            return state.isDemoMode ? "Demo Mode — Plug in Corne v4" : "\(state.layout.name) (Offline)"
        }
    }
}

/// Renders an individual ergonomic keycap with tap/hold legends, transparency inheritance, and live press glow.
struct KeycapView: View {
    let key: PhysicalKey
    let resolved: ResolvedKey
    let unit: Double
    let scale: Double
    let layerAccent: Color
    let isBaseLayer: Bool
    var isVialUnlockHighlight: Bool = false

    private var isInherited: Bool { resolved.inheritedFromLayer != nil }
    private var isBlank: Bool { resolved.decoded.isNoOp }

    var body: some View {
        let gap = 3.5 * scale
        let w = max(12, key.width * unit - gap)
        let h = max(12, key.height * unit - gap)
        let corner = 7.0 * scale
        let catColor = LayerTheme.categoryTint(for: resolved.decoded.category)

        ZStack {
            // Keycap body
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(backgroundColor)

            // Inner top highlight / rim
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(borderColor, lineWidth: resolved.isPressed || resolved.isActiveLayerHold ? 1.8 : 0.9)

            if !isBlank {
                VStack(spacing: 1 * scale) {
                    Text(resolved.decoded.primary)
                        .font(.system(
                            size: primaryFontSize(for: resolved.decoded.primary),
                            weight: isInherited ? .medium : .semibold,
                            design: .rounded
                        ))
                        .foregroundColor(primaryTextColor(categoryColor: catColor))
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)

                    if let secondary = resolved.decoded.secondary, !secondary.isEmpty {
                        Text(secondary)
                            .font(.system(size: 8.5 * scale, weight: .bold, design: .monospaced))
                            .foregroundColor(secondaryTextColor)
                            .padding(.horizontal, 3.5 * scale)
                            .padding(.vertical, 0.8 * scale)
                            .background(secondaryBadgeFill)
                            .clipShape(RoundedRectangle(cornerRadius: 3 * scale, style: .continuous))
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                }
                .padding(.horizontal, 3 * scale)
            }

            // Tiny corner glyph showing this key fell through from a lower layer via KC_TRNS
            if isInherited && !isBlank {
                VStack {
                    HStack {
                        Spacer()
                        Text("▽")
                            .font(.system(size: 7.5 * scale, weight: .bold))
                            .foregroundColor(.white.opacity(0.32))
                    }
                    Spacer()
                }
                .padding(3 * scale)
            }
        }
        .frame(width: w, height: h)
        .scaleEffect(resolved.isPressed ? 0.93 : 1.0)
        .shadow(
            color: resolved.isPressed ? layerAccent.opacity(0.75) : (resolved.isActiveLayerHold ? layerAccent.opacity(0.45) : Color.black.opacity(0.32)),
            radius: resolved.isPressed ? 7 * scale : 2 * scale,
            y: resolved.isPressed ? 0 : 1.5 * scale
        )
        .animation(.easeOut(duration: 0.06), value: resolved.isPressed)
        .help("\(resolved.decoded.qmkName)  [\(key.matrix.row),\(key.matrix.col)]")
    }

    private var backgroundColor: Color {
        if isVialUnlockHighlight {
            return Color(red: 1.0, green: 0.74, blue: 0.20).opacity(0.88)
        }
        if resolved.isPressed {
            return layerAccent.opacity(0.88)
        }
        if resolved.isActiveLayerHold {
            return layerAccent.opacity(0.32)
        }
        if isBlank {
            return Color.white.opacity(0.03)
        }
        if isInherited {
            return Color.white.opacity(0.055)
        }
        // Highlight keys explicitly defined on non-base layers so your eye jumps straight to them!
        if !isBaseLayer {
            return Color.white.opacity(0.15)
        }
        return Color.white.opacity(0.10)
    }

    private var borderColor: Color {
        if isVialUnlockHighlight {
            return .white
        }
        if resolved.isPressed {
            return .white.opacity(0.95)
        }
        if resolved.isActiveLayerHold {
            return layerAccent
        }
        if isBlank {
            return Color.white.opacity(0.06)
        }
        if isInherited {
            return Color.white.opacity(0.10)
        }
        if !isBaseLayer {
            return layerAccent.opacity(0.55)
        }
        return Color.white.opacity(0.20)
    }

    private func primaryTextColor(categoryColor: Color) -> Color {
        if isVialUnlockHighlight || resolved.isPressed { return .black }
        if isInherited { return Color.white.opacity(0.42) }
        return categoryColor
    }

    private var secondaryTextColor: Color {
        if resolved.isPressed { return .black.opacity(0.85) }
        if isInherited { return Color.white.opacity(0.36) }
        if resolved.decoded.category == .layer { return layerAccent }
        return Color.white.opacity(0.80)
    }

    private var secondaryBadgeFill: Color {
        if resolved.isPressed { return Color.black.opacity(0.15) }
        if isInherited { return Color.white.opacity(0.05) }
        if resolved.decoded.category == .layer { return layerAccent.opacity(0.20) }
        return Color.white.opacity(0.10)
    }

    private func primaryFontSize(for text: String) -> CGFloat {
        switch text.count {
        case 0...1: return 15.0 * scale
        case 2: return 13.0 * scale
        case 3: return 11.5 * scale
        default: return 10.0 * scale
        }
    }
}
