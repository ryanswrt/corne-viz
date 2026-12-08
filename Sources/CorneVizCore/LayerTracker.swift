import Foundation

/// Resolved visual key state for a single physical switch on the HUD.
public struct ResolvedKey: Equatable, Sendable {
    public let decoded: DecodedKey
    /// Non-nil when the key on the active layer is `KC_TRNS` and fell through to a lower layer.
    public let inheritedFromLayer: Int?
    /// True if this physical switch is currently held down.
    public let isPressed: Bool
    /// True if this key is currently acting as an active layer activator.
    public let isActiveLayerHold: Bool

    public init(
        decoded: DecodedKey,
        inheritedFromLayer: Int? = nil,
        isPressed: Bool = false,
        isActiveLayerHold: Bool = false
    ) {
        self.decoded = decoded
        self.inheritedFromLayer = inheritedFromLayer
        self.isPressed = isPressed
        self.isActiveLayerHold = isActiveLayerHold
    }
}

/// Deterministic QMK layer state tracker driven by physical switch matrix updates
/// (from VIA/Vial `id_switch_matrix_state`) or optional Raw HID layer-push packets.
public final class LayerTracker {
    /// `[layer][row][col]` raw 16-bit keycodes.
    public private(set) var keymap: [[[UInt16]]] = []
    public var keycodeVersion: KeycodeVersion = .modernV6
    /// Enables classic Corne Tri-Layer (holding Layer 1 + Layer 2 activates Layer 3).
    public var triLayerEnabled: Bool = true
    public var triLayerLower: Int = 1
    public var triLayerRaise: Int = 2
    public var triLayerAdjust: Int = 3

    /// Default base layer (changed by `DF(n)`).
    public private(set) var defaultLayer: Int = 0
    /// Persistently toggled layers (changed by `TG(n)`, `TO(n)`, `TT(n)`).
    public private(set) var toggledLayers: Set<Int> = []
    /// Currently pressed physical switches.
    public private(set) var pressedPositions: Set<MatrixPos> = []
    /// Active one-shot layer (cleared after the next non-layer key press).
    public private(set) var oneShotLayer: Int? = nil
    /// Optional explicit layer pushed directly by custom QMK firmware over Raw HID.
    public private(set) var firmwarePushedLayer: Int? = nil

    private struct HeldKeyInfo {
        let pressLayer: Int
        let decoded: DecodedKey
        let pressTime: TimeInterval
    }

    private var heldKeys: [MatrixPos: HeldKeyInfo] = [:]
    private var lastTTReleaseTime: [MatrixPos: TimeInterval] = [:]

    public init() {}

    public var layerCount: Int { keymap.count }

    public func loadKeymap(_ newKeymap: [[[UInt16]]], version: KeycodeVersion) {
        self.keymap = newKeymap
        self.keycodeVersion = version
        resetState()
    }

    public func resetState() {
        defaultLayer = 0
        toggledLayers.removeAll()
        pressedPositions.removeAll()
        heldKeys.removeAll()
        lastTTReleaseTime.removeAll()
        oneShotLayer = nil
        firmwarePushedLayer = nil
    }

    /// Accepts an unsolicited layer-state push from custom QMK firmware (e.g. `raw_hid_send([0xAA, layer])`).
    public func applyFirmwarePushedLayer(_ layer: Int) {
        guard layer >= 0 && layer < max(1, layerCount) else { return }
        firmwarePushedLayer = layer
    }

    /// Processes a new physical switch matrix snapshot (set of pressed `(row, col)` coordinates).
    /// Returns the new highest active layer index.
    @discardableResult
    public func updateMatrix(_ newPressed: Set<MatrixPos>, now: TimeInterval = Date().timeIntervalSinceReferenceDate) -> Int {
        let newlyPressed = newPressed.subtracting(pressedPositions)
        let newlyReleased = pressedPositions.subtracting(newPressed)
        pressedPositions = newPressed

        // Handle releases first (frees momentary layer holds cleanly)
        for pos in newlyReleased {
            if let info = heldKeys.removeValue(forKey: pos) {
                if case .tapToggle(let target) = info.decoded.layerAction {
                    let duration = now - info.pressTime
                    if duration < 0.22 {
                        // Quick tap on TT(n): check double-tap window
                        if let prev = lastTTReleaseTime[pos], (now - prev) < 0.35 {
                            toggleLayer(target)
                            lastTTReleaseTime.removeValue(forKey: pos)
                        } else {
                            lastTTReleaseTime[pos] = now
                        }
                    }
                }
            }
        }

        // Handle new presses using the layer active at press time (matching QMK semantics!)
        for pos in newlyPressed {
            let currentTop = activeLayer
            let (decoded, _) = resolveRaw(at: pos, fromLayer: currentTop)
            heldKeys[pos] = HeldKeyInfo(pressLayer: currentTop, decoded: decoded, pressTime: now)

            if let action = decoded.layerAction {
                switch action {
                case .toggle(let target):
                    toggleLayer(target)
                case .to(let target):
                    toggledLayers.removeAll()
                    if target != defaultLayer {
                        toggledLayers.insert(target)
                    }
                    oneShotLayer = nil
                case .defaultLayer(let target):
                    if target >= 0 && target < layerCount {
                        defaultLayer = target
                    }
                case .oneShot(let target):
                    if target >= 0 && target < layerCount {
                        oneShotLayer = (oneShotLayer == target) ? nil : target
                    }
                case .momentary, .layerTap, .tapToggle, .layerMod:
                    // Active while held (computed dynamically in `activeLayerStack`)
                    break
                }
            } else if oneShotLayer != nil && decoded.category != .modifier && !decoded.isNoOp {
                // Consume one-shot layer after a non-modifier keypress
                oneShotLayer = nil
            }
        }

        return activeLayer
    }

    private func toggleLayer(_ target: Int) {
        guard target >= 0 && target < layerCount else { return }
        if toggledLayers.contains(target) {
            toggledLayers.remove(target)
        } else {
            toggledLayers.insert(target)
        }
    }

    /// All currently active layers sorted ascending (base layer first, highest active layer last).
    public var activeLayers: [Int] {
        if let pushed = firmwarePushedLayer {
            return pushed == defaultLayer ? [defaultLayer] : [defaultLayer, pushed].sorted()
        }

        var set = Set<Int>([defaultLayer])
        set.formUnion(toggledLayers)

        for info in heldKeys.values {
            guard let action = info.decoded.layerAction else { continue }
            switch action {
            case .momentary(let target),
                 .layerTap(let target, _),
                 .tapToggle(let target),
                 .layerMod(let target, _):
                if target >= 0 && target < max(1, layerCount) {
                    set.insert(target)
                }
            default:
                break
            }
        }

        if let osl = oneShotLayer, osl >= 0 && osl < max(1, layerCount) {
            set.insert(osl)
        }

        // Classic Corne Tri-Layer (Lower + Raise => Adjust)
        if triLayerEnabled,
           triLayerAdjust < layerCount,
           set.contains(triLayerLower),
           set.contains(triLayerRaise) {
            set.insert(triLayerAdjust)
        }

        return set.sorted()
    }

    /// The highest active layer currently in effect.
    public var activeLayer: Int {
        activeLayers.last ?? defaultLayer
    }

    /// True whenever a Shift key (KC_LSFT, KC_RSFT, Shift Mod-Tap, or Shift Layer-Mod) is currently held.
    public var isShiftActive: Bool {
        heldKeys.values.contains { info in
            KeycodeDecoder.isShiftModifier(info.decoded.rawCode, version: keycodeVersion)
        }
    }

    /// Resolves what a key at `pos` does when viewing `displayLayer` (either live `activeLayer` or a manual preview layer).
    public func resolveKey(at pos: MatrixPos, displayLayer: Int) -> ResolvedKey {
        let isPressed = pressedPositions.contains(pos)
        let isActiveHold: Bool = {
            guard let info = heldKeys[pos], let action = info.decoded.layerAction else { return false }
            switch action {
            case .momentary, .layerTap, .tapToggle, .layerMod: return true
            default: return false
            }
        }()

        let (rawDecoded, inherited) = resolveRaw(at: pos, fromLayer: displayLayer)
        let decoded = isShiftActive ? KeycodeDecoder.applyingShift(to: rawDecoded, version: keycodeVersion) : rawDecoded
        return ResolvedKey(
            decoded: decoded,
            inheritedFromLayer: inherited,
            isPressed: isPressed,
            isActiveLayerHold: isActiveHold
        )
    }

    /// Resolves `KC_TRNS` by walking down active layers (or down to `defaultLayer` when previewing).
    private func resolveRaw(at pos: MatrixPos, fromLayer: Int) -> (DecodedKey, Int?) {
        guard !keymap.isEmpty else {
            return (KeycodeDecoder.decode(0, version: keycodeVersion), nil)
        }

        let clampedStart = max(0, min(fromLayer, keymap.count - 1))
        let topCode = rawKeycode(layer: clampedStart, pos: pos)
        if topCode != 0x0001 {
            return (KeycodeDecoder.decode(topCode, version: keycodeVersion), nil)
        }

        // Walk down active layers below `clampedStart`, then fall back to `defaultLayer` and `0`
        var fallbackOrder = Array(activeLayers.filter { $0 < clampedStart }.reversed())
        if !fallbackOrder.contains(defaultLayer) && defaultLayer < clampedStart {
            fallbackOrder.append(defaultLayer)
        }
        if !fallbackOrder.contains(0) && clampedStart > 0 {
            fallbackOrder.append(0)
        }

        for layer in fallbackOrder {
            let code = rawKeycode(layer: layer, pos: pos)
            if code != 0x0001 {
                return (KeycodeDecoder.decode(code, version: keycodeVersion), layer)
            }
        }

        return (KeycodeDecoder.decode(0x0001, version: keycodeVersion), nil)
    }

    public func rawKeycode(layer: Int, pos: MatrixPos) -> UInt16 {
        guard layer >= 0 && layer < keymap.count,
              pos.row >= 0 && pos.row < keymap[layer].count,
              pos.col >= 0 && pos.col < keymap[layer][pos.row].count else {
            return 0x0000
        }
        return keymap[layer][pos.row][pos.col]
    }
}
