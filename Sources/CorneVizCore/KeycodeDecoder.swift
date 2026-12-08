import Foundation

/// Specifies which QMK quantum keycode numbering scheme is used.
public enum KeycodeVersion: String, CaseIterable, Codable, Sendable {
    case auto
    /// Modern QMK (>= 0.22 / VIA v11-v12 / Vial protocol >= 6)
    case modernV6
    /// Legacy QMK (< 0.22 / VIA v9 / Vial protocol <= 5)
    case legacyV5

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .modernV6: return "Modern (QMK 0.22+ / VIA v12 / Vial v6)"
        case .legacyV5: return "Legacy (Vial v5 / VIA v9)"
        }
    }
}

/// Semantic category used for color-coding keycaps on the HUD.
public enum KeyCategory: Equatable, Sendable {
    case alpha
    case number
    case symbol
    case navigation
    case modifier
    case layer
    case media
    case function
    case system
    case transparent
    case none
    case custom
}

/// Layer action decoded from a QMK keycode, used by `LayerTracker`.
public enum LayerAction: Equatable, Sendable {
    case momentary(Int)          // MO(n)
    case layerTap(Int, UInt16)   // LT(n, kc)
    case toggle(Int)             // TG(n)
    case to(Int)                 // TO(n)
    case defaultLayer(Int)       // DF(n)
    case oneShot(Int)            // OSL(n)
    case tapToggle(Int)          // TT(n)
    case layerMod(Int, UInt8)    // LM(n, mod)
}

/// Human-friendly rendered keycap information.
public struct DecodedKey: Equatable, Sendable {
    public let rawCode: UInt16
    /// Primary legend shown prominently on the keycap (e.g., "A", "⏎", "SPC", "L1").
    public let primary: String
    /// Optional secondary legend (e.g., hold action on LT/MT, shifted symbol, or mod prefix).
    public let secondary: String?
    /// Full QMK keycode name for tooltips/debugging (e.g., "LT(1, KC_SPC)").
    public let qmkName: String
    public let category: KeyCategory
    public let layerAction: LayerAction?

    public init(
        rawCode: UInt16,
        primary: String,
        secondary: String? = nil,
        qmkName: String,
        category: KeyCategory,
        layerAction: LayerAction? = nil
    ) {
        self.rawCode = rawCode
        self.primary = primary
        self.secondary = secondary
        self.qmkName = qmkName
        self.category = category
        self.layerAction = layerAction
    }

    public var isTransparent: Bool { rawCode == 0x0001 }
    public var isNoOp: Bool { rawCode == 0x0000 }
}

/// Decodes 16-bit QMK / VIA / Vial keycodes (and string keycode names from JSON/.vil files).
public enum KeycodeDecoder {

    /// Heuristically detects whether a set of keycodes uses modern (v6) or legacy (v5) quantum ranges.
    public static func detectVersion(
        viaProtocol: UInt16,
        vialProtocol: UInt32?,
        sampleKeycodes: [UInt16]
    ) -> KeycodeVersion {
        // Inspect actual keycodes from EEPROM first when unambiguous
        var modernHits = 0
        var legacyHits = 0
        for code in sampleKeycodes {
            if (0x2000...0x3FFF).contains(code) { modernHits += 2 }
            if (0x5220...0x52DF).contains(code) { modernHits += 2 }
            if (0x7700...0x78FF).contains(code) || code == 0x7C00 || code == 0x7C77 || code == 0x7C78 { modernHits += 2 }
            if (0x6000...0x76FF).contains(code) { legacyHits += 2 }
            if (0x5100...0x511F).contains(code) || (0x5300...0x531F).contains(code) || code == 0x5C00 { legacyHits += 2 }
        }
        if modernHits > legacyHits { return .modernV6 }
        if legacyHits > modernHits { return .legacyV5 }

        if let vp = vialProtocol {
            if vp >= 6 { return .modernV6 }
            if vp > 0 { return .legacyV5 }
        }
        if viaProtocol >= 0x000B {
            return .modernV6
        }
        return .modernV6
    }

    /// Decode a 16-bit QMK keycode into display legends and layer metadata.
    public static func decode(_ code: UInt16, version: KeycodeVersion = .modernV6) -> DecodedKey {
        let useLegacy = (version == .legacyV5)

        // KC_NO / KC_TRNS
        if code == 0x0000 {
            return DecodedKey(rawCode: code, primary: "", qmkName: "KC_NO", category: .none)
        }
        if code == 0x0001 {
            return DecodedKey(rawCode: code, primary: "▽", qmkName: "KC_TRNS", category: .transparent)
        }

        // Basic 8-bit HID keycodes (0x0004...0x00FF)
        if code <= 0x00FF {
            return decodeBasic(UInt8(code))
        }

        // Modified basic keycodes: QK_MODS (0x0100...0x1FFF) — identical in v5 and v6
        if (0x0100...0x1FFF).contains(code) {
            let mods = UInt8((code >> 8) & 0x1F)
            let base = UInt8(code & 0xFF)
            let baseKey = decodeBasic(base)

            // Special pretty symbols for Shift + common symbol/number keys (e.g. S(KC_9) -> "(")
            if mods == 0x02 || mods == 0x12, let shifted = shiftedSymbol(for: base) {
                return DecodedKey(
                    rawCode: code,
                    primary: shifted,
                    secondary: nil,
                    qmkName: "LSFT(\(baseKey.qmkName))",
                    category: .symbol
                )
            }
            let modSymbols = formatModBits(mods)
            return DecodedKey(
                rawCode: code,
                primary: baseKey.primary,
                secondary: modSymbols,
                qmkName: "\(formatModMacro(mods))(\(baseKey.qmkName))",
                category: baseKey.category == .alpha ? .custom : baseKey.category
            )
        }

        // Layer-Tap: LT(layer, kc) — 0x4000...0x4FFF in both v5 and v6
        if (0x4000...0x4FFF).contains(code) {
            let layer = Int((code >> 8) & 0x0F)
            let tapCode = code & 0x00FF
            let tapKey = decodeBasic(UInt8(tapCode))
            return DecodedKey(
                rawCode: code,
                primary: tapKey.primary.isEmpty ? "L\(layer)" : tapKey.primary,
                secondary: "L\(layer)",
                qmkName: "LT(\(layer), \(tapKey.qmkName))",
                category: .layer,
                layerAction: .layerTap(layer, tapCode)
            )
        }

        // VIA / Vial Tri-Layer keys (FN_MO13 / FN_MO23 and QMK TL_LOWR / TL_UPPR)
        // Supported across both v5 (0x5F10/0x5F11) and v6 (0x7C77/0x7C78 or 0x5F10/0x5F11)
        if code == 0x5F10 || code == 0x7C77 {
            return DecodedKey(
                rawCode: code,
                primary: "MO 1",
                secondary: "L1/3",
                qmkName: code == 0x5F10 ? "FN_MO13" : "TL_LOWR",
                category: .layer,
                layerAction: .momentary(1)
            )
        }
        if code == 0x5F11 || code == 0x7C78 {
            return DecodedKey(
                rawCode: code,
                primary: "MO 2",
                secondary: "L2/3",
                qmkName: code == 0x5F11 ? "FN_MO23" : "TL_UPPR",
                category: .layer,
                layerAction: .momentary(2)
            )
        }

        if useLegacy {
            return decodeQuantumLegacy(code)
        } else {
            return decodeQuantumModern(code)
        }
    }

    // MARK: - Modern QMK (v0.22+ / VIA v11-12 / Vial v6)

    private static func decodeQuantumModern(_ code: UInt16) -> DecodedKey {
        // Mod-Tap: 0x2000...0x3FFF
        if (0x2000...0x3FFF).contains(code) {
            let mods = UInt8((code >> 8) & 0x1F)
            let tapCode = UInt8(code & 0xFF)
            let tapKey = decodeBasic(tapCode)
            let modLabel = formatModBits(mods)
            return DecodedKey(
                rawCode: code,
                primary: tapKey.primary,
                secondary: modLabel,
                qmkName: "MT(\(formatModMacro(mods)), \(tapKey.qmkName))",
                category: tapKey.category == .alpha ? .alpha : .modifier
            )
        }

        // Layer-Mod: 0x5000...0x51FF -> LM(layer, mod)
        if (0x5000...0x51FF).contains(code) {
            let layer = Int((code >> 5) & 0x0F)
            let mod = UInt8(code & 0x1F)
            return DecodedKey(
                rawCode: code,
                primary: "L\(layer)",
                secondary: formatModBits(mod),
                qmkName: "LM(\(layer), \(formatModMacro(mod)))",
                category: .layer,
                layerAction: .layerMod(layer, mod)
            )
        }

        // TO(n): 0x5200...0x521F
        if (0x5200...0x521F).contains(code) {
            let layer = Int(code & 0x1F)
            return DecodedKey(
                rawCode: code,
                primary: "TO \(layer)",
                secondary: "LAYER",
                qmkName: "TO(\(layer))",
                category: .layer,
                layerAction: .to(layer)
            )
        }

        // MO(n): 0x5220...0x523F
        if (0x5220...0x523F).contains(code) {
            let layer = Int(code & 0x1F)
            return DecodedKey(
                rawCode: code,
                primary: "MO \(layer)",
                secondary: "HOLD",
                qmkName: "MO(\(layer))",
                category: .layer,
                layerAction: .momentary(layer)
            )
        }

        // DF(n): 0x5240...0x525F
        if (0x5240...0x525F).contains(code) {
            let layer = Int(code & 0x1F)
            return DecodedKey(
                rawCode: code,
                primary: "DF \(layer)",
                secondary: "BASE",
                qmkName: "DF(\(layer))",
                category: .layer,
                layerAction: .defaultLayer(layer)
            )
        }

        // TG(n): 0x5260...0x527F
        if (0x5260...0x527F).contains(code) {
            let layer = Int(code & 0x1F)
            return DecodedKey(
                rawCode: code,
                primary: "TG \(layer)",
                secondary: "TOG",
                qmkName: "TG(\(layer))",
                category: .layer,
                layerAction: .toggle(layer)
            )
        }

        // OSL(n): 0x5280...0x529F
        if (0x5280...0x529F).contains(code) {
            let layer = Int(code & 0x1F)
            return DecodedKey(
                rawCode: code,
                primary: "OSL \(layer)",
                secondary: "1-SHOT",
                qmkName: "OSL(\(layer))",
                category: .layer,
                layerAction: .oneShot(layer)
            )
        }

        // OSM(mod): 0x52A0...0x52BF
        if (0x52A0...0x52BF).contains(code) {
            let mod = UInt8(code & 0x1F)
            return DecodedKey(
                rawCode: code,
                primary: formatModBits(mod),
                secondary: "1-SHOT",
                qmkName: "OSM(\(formatModMacro(mod)))",
                category: .modifier
            )
        }

        // TT(n): 0x52C0...0x52DF
        if (0x52C0...0x52DF).contains(code) {
            let layer = Int(code & 0x1F)
            return DecodedKey(
                rawCode: code,
                primary: "TT \(layer)",
                secondary: "TAP/H",
                qmkName: "TT(\(layer))",
                category: .layer,
                layerAction: .tapToggle(layer)
            )
        }

        // Persistent Default Layer PDF(n): 0x52E0...0x52FF (QMK 0.25+)
        if (0x52E0...0x52FF).contains(code) {
            let layer = Int(code & 0x1F)
            return DecodedKey(
                rawCode: code,
                primary: "PDF \(layer)",
                secondary: "BASE",
                qmkName: "PDF(\(layer))",
                category: .layer,
                layerAction: .defaultLayer(layer)
            )
        }

        // Tap Dance: 0x5700...0x57FF
        if (0x5700...0x57FF).contains(code) {
            let idx = Int(code & 0xFF)
            return DecodedKey(rawCode: code, primary: "TD\(idx)", secondary: "DANCE", qmkName: "TD(\(idx))", category: .custom)
        }

        // Macros: 0x7700...0x77FF
        if (0x7700...0x77FF).contains(code) {
            let idx = Int(code & 0xFF)
            return DecodedKey(rawCode: code, primary: "M\(idx)", secondary: "MACRO", qmkName: "M\(idx)", category: .custom)
        }

        // System / RGB / Boot / Caps Word / Custom
        switch code {
        case 0x7C00:
            return DecodedKey(rawCode: code, primary: "BOOT", qmkName: "QK_BOOT", category: .system)
        case 0x7C01:
            return DecodedKey(rawCode: code, primary: "DBUG", qmkName: "DB_TOGG", category: .system)
        case 0x7C02:
            return DecodedKey(rawCode: code, primary: "EECLR", qmkName: "EE_CLR", category: .system)
        case 0x7C73:
            return DecodedKey(rawCode: code, primary: "CAPS W", qmkName: "CW_TOGG", category: .modifier)
        case 0x7800...0x78FF:
            return decodeRGB(code)
        case 0x7E00...0x7E3F:
            let idx = Int(code - 0x7E00)
            return DecodedKey(rawCode: code, primary: "USR\(idx)", qmkName: "USER\(idx)", category: .custom)
        default:
            return DecodedKey(rawCode: code, primary: String(format: "%04X", code), qmkName: String(format: "0x%04X", code), category: .custom)
        }
    }

    // MARK: - Legacy QMK (pre-0.22 / VIA v9 / Vial v5)

    private static func decodeQuantumLegacy(_ code: UInt16) -> DecodedKey {
        // Mod-Tap: 0x6000...0x7FFF
        if (0x6000...0x7FFF).contains(code) {
            let mods = UInt8((code >> 8) & 0x1F)
            let tapCode = UInt8(code & 0xFF)
            let tapKey = decodeBasic(tapCode)
            let modLabel = formatModBits(mods)
            return DecodedKey(
                rawCode: code,
                primary: tapKey.primary,
                secondary: modLabel,
                qmkName: "MT(\(formatModMacro(mods)), \(tapKey.qmkName))",
                category: tapKey.category == .alpha ? .alpha : .modifier
            )
        }

        // TO(n): 0x5000...0x50FF
        if (0x5000...0x50FF).contains(code) {
            let layer = Int(code & 0x1F)
            return DecodedKey(rawCode: code, primary: "TO \(layer)", secondary: "LAYER", qmkName: "TO(\(layer))", category: .layer, layerAction: .to(layer))
        }

        // MO(n): 0x5100...0x51FF
        if (0x5100...0x51FF).contains(code) {
            let layer = Int(code & 0x1F)
            return DecodedKey(rawCode: code, primary: "MO \(layer)", secondary: "HOLD", qmkName: "MO(\(layer))", category: .layer, layerAction: .momentary(layer))
        }

        // DF(n): 0x5200...0x52FF
        if (0x5200...0x52FF).contains(code) {
            let layer = Int(code & 0x1F)
            return DecodedKey(rawCode: code, primary: "DF \(layer)", secondary: "BASE", qmkName: "DF(\(layer))", category: .layer, layerAction: .defaultLayer(layer))
        }

        // TG(n): 0x5300...0x53FF
        if (0x5300...0x53FF).contains(code) {
            let layer = Int(code & 0x1F)
            return DecodedKey(rawCode: code, primary: "TG \(layer)", secondary: "TOG", qmkName: "TG(\(layer))", category: .layer, layerAction: .toggle(layer))
        }

        // OSL(n): 0x5400...0x54FF
        if (0x5400...0x54FF).contains(code) {
            let layer = Int(code & 0x1F)
            return DecodedKey(rawCode: code, primary: "OSL \(layer)", secondary: "1-SHOT", qmkName: "OSL(\(layer))", category: .layer, layerAction: .oneShot(layer))
        }

        // OSM(mod): 0x5500...0x55FF
        if (0x5500...0x55FF).contains(code) {
            let mod = UInt8(code & 0x1F)
            return DecodedKey(rawCode: code, primary: formatModBits(mod), secondary: "1-SHOT", qmkName: "OSM(\(formatModMacro(mod)))", category: .modifier)
        }

        // Tap Dance: 0x5700...0x57FF
        if (0x5700...0x57FF).contains(code) {
            let idx = Int(code & 0xFF)
            return DecodedKey(rawCode: code, primary: "TD\(idx)", secondary: "DANCE", qmkName: "TD(\(idx))", category: .custom)
        }

        // TT(n): 0x5800...0x58FF
        if (0x5800...0x58FF).contains(code) {
            let layer = Int(code & 0x1F)
            return DecodedKey(rawCode: code, primary: "TT \(layer)", secondary: "TAP/H", qmkName: "TT(\(layer))", category: .layer, layerAction: .tapToggle(layer))
        }

        // LM(layer, mod): 0x5900...0x59FF
        if (0x5900...0x59FF).contains(code) {
            let layer = Int((code >> 4) & 0x0F)
            let mod = UInt8(code & 0x0F)
            return DecodedKey(rawCode: code, primary: "L\(layer)", secondary: formatModBits(mod), qmkName: "LM(\(layer), \(formatModMacro(mod)))", category: .layer, layerAction: .layerMod(layer, mod))
        }

        if code == 0x5C00 {
            return DecodedKey(rawCode: code, primary: "BOOT", qmkName: "RESET", category: .system)
        }
        if (0x5F12...0x5F8F).contains(code) {
            let idx = Int(code - 0x5F12)
            return DecodedKey(rawCode: code, primary: "M\(idx)", secondary: "MACRO", qmkName: "M\(idx)", category: .custom)
        }
        if (0x5CC2...0x5CE0).contains(code) {
            return DecodedKey(rawCode: code, primary: "RGB", qmkName: String(format: "RGB_%04X", code), category: .system)
        }

        return DecodedKey(rawCode: code, primary: String(format: "%04X", code), qmkName: String(format: "0x%04X", code), category: .custom)
    }

    // MARK: - Basic HID Keycodes (0x00...0xFF)

    private static func decodeBasic(_ code: UInt8) -> DecodedKey {
        let raw = UInt16(code)
        switch code {
        case 0x00: return DecodedKey(rawCode: raw, primary: "", qmkName: "KC_NO", category: .none)
        case 0x01: return DecodedKey(rawCode: raw, primary: "▽", qmkName: "KC_TRNS", category: .transparent)
        case 0x04...0x1D:
            let ch = String(UnicodeScalar(65 + Int(code - 0x04))!)
            return DecodedKey(rawCode: raw, primary: ch, qmkName: "KC_\(ch)", category: .alpha)
        case 0x1E...0x26:
            let n = Int(code - 0x1E) + 1
            return DecodedKey(rawCode: raw, primary: "\(n)", qmkName: "KC_\(n)", category: .number)
        case 0x27: return DecodedKey(rawCode: raw, primary: "0", qmkName: "KC_0", category: .number)
        case 0x28: return DecodedKey(rawCode: raw, primary: "⏎", qmkName: "KC_ENT", category: .navigation)
        case 0x29: return DecodedKey(rawCode: raw, primary: "⎋", qmkName: "KC_ESC", category: .navigation)
        case 0x2A: return DecodedKey(rawCode: raw, primary: "⌫", qmkName: "KC_BSPC", category: .navigation)
        case 0x2B: return DecodedKey(rawCode: raw, primary: "⇥", qmkName: "KC_TAB", category: .navigation)
        case 0x2C: return DecodedKey(rawCode: raw, primary: "␣", qmkName: "KC_SPC", category: .navigation)
        case 0x2D: return DecodedKey(rawCode: raw, primary: "-", qmkName: "KC_MINS", category: .symbol)
        case 0x2E: return DecodedKey(rawCode: raw, primary: "=", qmkName: "KC_EQL", category: .symbol)
        case 0x2F: return DecodedKey(rawCode: raw, primary: "[", qmkName: "KC_LBRC", category: .symbol)
        case 0x30: return DecodedKey(rawCode: raw, primary: "]", qmkName: "KC_RBRC", category: .symbol)
        case 0x31: return DecodedKey(rawCode: raw, primary: "\\", qmkName: "KC_BSLS", category: .symbol)
        case 0x32: return DecodedKey(rawCode: raw, primary: "#", qmkName: "KC_NUHS", category: .symbol)
        case 0x33: return DecodedKey(rawCode: raw, primary: ";", qmkName: "KC_SCLN", category: .symbol)
        case 0x34: return DecodedKey(rawCode: raw, primary: "'", qmkName: "KC_QUOT", category: .symbol)
        case 0x35: return DecodedKey(rawCode: raw, primary: "`", qmkName: "KC_GRV", category: .symbol)
        case 0x36: return DecodedKey(rawCode: raw, primary: ",", qmkName: "KC_COMM", category: .symbol)
        case 0x37: return DecodedKey(rawCode: raw, primary: ".", qmkName: "KC_DOT", category: .symbol)
        case 0x38: return DecodedKey(rawCode: raw, primary: "/", qmkName: "KC_SLSH", category: .symbol)
        case 0x39: return DecodedKey(rawCode: raw, primary: "⇪", qmkName: "KC_CAPS", category: .modifier)
        case 0x3A...0x45:
            let f = Int(code - 0x3A) + 1
            return DecodedKey(rawCode: raw, primary: "F\(f)", qmkName: "KC_F\(f)", category: .function)
        case 0x46: return DecodedKey(rawCode: raw, primary: "PRSC", qmkName: "KC_PSCR", category: .system)
        case 0x47: return DecodedKey(rawCode: raw, primary: "SCRL", qmkName: "KC_SCRL", category: .system)
        case 0x48: return DecodedKey(rawCode: raw, primary: "PAUS", qmkName: "KC_PAUS", category: .system)
        case 0x49: return DecodedKey(rawCode: raw, primary: "INS", qmkName: "KC_INS", category: .navigation)
        case 0x4A: return DecodedKey(rawCode: raw, primary: "HOME", qmkName: "KC_HOME", category: .navigation)
        case 0x4B: return DecodedKey(rawCode: raw, primary: "PGUP", qmkName: "KC_PGUP", category: .navigation)
        case 0x4C: return DecodedKey(rawCode: raw, primary: "⌦", qmkName: "KC_DEL", category: .navigation)
        case 0x4D: return DecodedKey(rawCode: raw, primary: "END", qmkName: "KC_END", category: .navigation)
        case 0x4E: return DecodedKey(rawCode: raw, primary: "PGDN", qmkName: "KC_PGDN", category: .navigation)
        case 0x4F: return DecodedKey(rawCode: raw, primary: "→", qmkName: "KC_RGHT", category: .navigation)
        case 0x50: return DecodedKey(rawCode: raw, primary: "←", qmkName: "KC_LEFT", category: .navigation)
        case 0x51: return DecodedKey(rawCode: raw, primary: "↓", qmkName: "KC_DOWN", category: .navigation)
        case 0x52: return DecodedKey(rawCode: raw, primary: "↑", qmkName: "KC_UP", category: .navigation)
        case 0x53: return DecodedKey(rawCode: raw, primary: "NUM", qmkName: "KC_NUM", category: .modifier)
        case 0x54: return DecodedKey(rawCode: raw, primary: "/", qmkName: "KC_PSLS", category: .number)
        case 0x55: return DecodedKey(rawCode: raw, primary: "*", qmkName: "KC_PAST", category: .number)
        case 0x56: return DecodedKey(rawCode: raw, primary: "-", qmkName: "KC_PMNS", category: .number)
        case 0x57: return DecodedKey(rawCode: raw, primary: "+", qmkName: "KC_PPLS", category: .number)
        case 0x58: return DecodedKey(rawCode: raw, primary: "⏎", qmkName: "KC_PENT", category: .number)
        case 0x59...0x61:
            let n = Int(code - 0x59) + 1
            return DecodedKey(rawCode: raw, primary: "\(n)", qmkName: "KC_P\(n)", category: .number)
        case 0x62: return DecodedKey(rawCode: raw, primary: "0", qmkName: "KC_P0", category: .number)
        case 0x63: return DecodedKey(rawCode: raw, primary: ".", qmkName: "KC_PDOT", category: .number)
        case 0x64: return DecodedKey(rawCode: raw, primary: "\\", qmkName: "KC_NUBS", category: .symbol)
        case 0x65: return DecodedKey(rawCode: raw, primary: "MENU", qmkName: "KC_APP", category: .system)
        case 0x68...0x73:
            let f = Int(code - 0x68) + 13
            return DecodedKey(rawCode: raw, primary: "F\(f)", qmkName: "KC_F\(f)", category: .function)

        // Media & System keys (QMK internal 0xA5..0xDF)
        case 0xA5: return DecodedKey(rawCode: raw, primary: "PWR", qmkName: "KC_PWR", category: .system)
        case 0xA6: return DecodedKey(rawCode: raw, primary: "SLEP", qmkName: "KC_SLEP", category: .system)
        case 0xA8: return DecodedKey(rawCode: raw, primary: "🔇", qmkName: "KC_MUTE", category: .media)
        case 0xA9: return DecodedKey(rawCode: raw, primary: "🔊", qmkName: "KC_VOLU", category: .media)
        case 0xAA: return DecodedKey(rawCode: raw, primary: "🔉", qmkName: "KC_VOLD", category: .media)
        case 0xAB: return DecodedKey(rawCode: raw, primary: "⏭", qmkName: "KC_MNXT", category: .media)
        case 0xAC: return DecodedKey(rawCode: raw, primary: "⏮", qmkName: "KC_MPRV", category: .media)
        case 0xAD: return DecodedKey(rawCode: raw, primary: "⏹", qmkName: "KC_MSTP", category: .media)
        case 0xAE: return DecodedKey(rawCode: raw, primary: "⏯", qmkName: "KC_MPLY", category: .media)
        case 0xBD: return DecodedKey(rawCode: raw, primary: "☀+", qmkName: "KC_BRIU", category: .media)
        case 0xBE: return DecodedKey(rawCode: raw, primary: "☀-", qmkName: "KC_BRID", category: .media)

        // Mouse keys (QMK 0xCD..0xDF)
        case 0xCD: return DecodedKey(rawCode: raw, primary: "M↑", qmkName: "MS_UP", category: .navigation)
        case 0xCE: return DecodedKey(rawCode: raw, primary: "M↓", qmkName: "MS_DOWN", category: .navigation)
        case 0xCF: return DecodedKey(rawCode: raw, primary: "M←", qmkName: "MS_LEFT", category: .navigation)
        case 0xD0: return DecodedKey(rawCode: raw, primary: "M→", qmkName: "MS_RGHT", category: .navigation)
        case 0xD1: return DecodedKey(rawCode: raw, primary: "BTN1", qmkName: "MS_BTN1", category: .navigation)
        case 0xD2: return DecodedKey(rawCode: raw, primary: "BTN2", qmkName: "MS_BTN2", category: .navigation)
        case 0xD3: return DecodedKey(rawCode: raw, primary: "BTN3", qmkName: "MS_BTN3", category: .navigation)
        case 0xD9: return DecodedKey(rawCode: raw, primary: "WH↑", qmkName: "MS_WHLU", category: .navigation)
        case 0xDA: return DecodedKey(rawCode: raw, primary: "WH↓", qmkName: "MS_WHLD", category: .navigation)
        case 0xDB: return DecodedKey(rawCode: raw, primary: "WH←", qmkName: "MS_WHLL", category: .navigation)
        case 0xDC: return DecodedKey(rawCode: raw, primary: "WH→", qmkName: "MS_WHLR", category: .navigation)

        // Modifiers (0xE0...0xE7)
        case 0xE0: return DecodedKey(rawCode: raw, primary: "⌃", qmkName: "KC_LCTL", category: .modifier)
        case 0xE1: return DecodedKey(rawCode: raw, primary: "⇧", qmkName: "KC_LSFT", category: .modifier)
        case 0xE2: return DecodedKey(rawCode: raw, primary: "⌥", qmkName: "KC_LALT", category: .modifier)
        case 0xE3: return DecodedKey(rawCode: raw, primary: "⌘", qmkName: "KC_LGUI", category: .modifier)
        case 0xE4: return DecodedKey(rawCode: raw, primary: "⌃", qmkName: "KC_RCTL", category: .modifier)
        case 0xE5: return DecodedKey(rawCode: raw, primary: "⇧", qmkName: "KC_RSFT", category: .modifier)
        case 0xE6: return DecodedKey(rawCode: raw, primary: "⌥", qmkName: "KC_RALT", category: .modifier)
        case 0xE7: return DecodedKey(rawCode: raw, primary: "⌘", qmkName: "KC_RGUI", category: .modifier)

        default:
            return DecodedKey(rawCode: raw, primary: String(format: "%02X", code), qmkName: String(format: "0x%02X", code), category: .custom)
        }
    }

    private static func decodeRGB(_ code: UInt16) -> DecodedKey {
        switch code {
        case 0x7820, 0x7840: return DecodedKey(rawCode: code, primary: "RGB", secondary: "TOG", qmkName: "RGB_TOG", category: .system)
        case 0x7821, 0x7841: return DecodedKey(rawCode: code, primary: "RGB", secondary: "MOD", qmkName: "RGB_MOD", category: .system)
        case 0x7822, 0x7842: return DecodedKey(rawCode: code, primary: "RGB", secondary: "RMOD", qmkName: "RGB_RMOD", category: .system)
        case 0x7823, 0x7843: return DecodedKey(rawCode: code, primary: "HUE+", qmkName: "RGB_HUI", category: .system)
        case 0x7824, 0x7844: return DecodedKey(rawCode: code, primary: "HUE-", qmkName: "RGB_HUD", category: .system)
        case 0x7825, 0x7845: return DecodedKey(rawCode: code, primary: "SAT+", qmkName: "RGB_SAI", category: .system)
        case 0x7826, 0x7846: return DecodedKey(rawCode: code, primary: "SAT-", qmkName: "RGB_SAD", category: .system)
        case 0x7827, 0x7847: return DecodedKey(rawCode: code, primary: "BRI+", qmkName: "RGB_VAI", category: .system)
        case 0x7828, 0x7848: return DecodedKey(rawCode: code, primary: "BRI-", qmkName: "RGB_VAD", category: .system)
        case 0x7829, 0x7849: return DecodedKey(rawCode: code, primary: "SPD+", qmkName: "RGB_SPI", category: .system)
        case 0x782A, 0x784A: return DecodedKey(rawCode: code, primary: "SPD-", qmkName: "RGB_SPD", category: .system)
        default:
            return DecodedKey(rawCode: code, primary: "RGB", qmkName: String(format: "RGB_%04X", code), category: .system)
        }
    }

    private static func shiftedSymbol(for basic: UInt8) -> String? {
        switch basic {
        case 0x1E: return "!"
        case 0x1F: return "@"
        case 0x20: return "#"
        case 0x21: return "$"
        case 0x22: return "%"
        case 0x23: return "^"
        case 0x24: return "&"
        case 0x25: return "*"
        case 0x26: return "("
        case 0x27: return ")"
        case 0x2D: return "_"
        case 0x2E: return "+"
        case 0x2F: return "{"
        case 0x30: return "}"
        case 0x31: return "|"
        case 0x33: return ":"
        case 0x34: return "\""
        case 0x35: return "~"
        case 0x36: return "<"
        case 0x37: return ">"
        case 0x38: return "?"
        default: return nil
        }
    }

    /// Returns true if holding this keycode engages Shift (KC_LSFT, KC_RSFT, Shift Mod-Tap, or Shift Layer-Mod).
    public static func isShiftModifier(_ code: UInt16, version: KeycodeVersion = .modernV6) -> Bool {
        if code == 0x00E1 || code == 0x00E5 { return true }
        let useLegacy = (version == .legacyV5)
        if useLegacy {
            if (0x6000...0x7FFF).contains(code) { return ((code >> 8) & 0x02) != 0 }
            if (0x5900...0x59FF).contains(code) { return (code & 0x02) != 0 }
        } else {
            if (0x2000...0x3FFF).contains(code) { return ((code >> 8) & 0x02) != 0 }
            if (0x5000...0x51FF).contains(code) { return (code & 0x02) != 0 }
        }
        return false
    }

    /// Transforms a decoded key into its Shift-modified legend when Shift is held (e.g., `,` → `<`, `1` → `!`, `/` → `?`).
    public static func applyingShift(to decoded: DecodedKey, version: KeycodeVersion = .modernV6) -> DecodedKey {
        let code = decoded.rawCode
        // Plain basic keycode (0x0004...0x00FF)
        if code <= 0x00FF {
            if let shifted = shiftedSymbol(for: UInt8(code)) {
                return DecodedKey(
                    rawCode: code,
                    primary: shifted,
                    secondary: decoded.secondary,
                    qmkName: "⇧ \(decoded.qmkName)",
                    category: .symbol,
                    layerAction: decoded.layerAction
                )
            }
            return decoded
        }
        // Layer-Tap or Mod-Tap whose tap key is a shiftable symbol/number
        let isLayerTap = (0x4000...0x4FFF).contains(code)
        let isModTap = (version == .legacyV5) ? (0x6000...0x7FFF).contains(code) : (0x2000...0x3FFF).contains(code)
        if isLayerTap || isModTap {
            let tapBasic = UInt8(code & 0xFF)
            if let shifted = shiftedSymbol(for: tapBasic) {
                return DecodedKey(
                    rawCode: code,
                    primary: shifted,
                    secondary: decoded.secondary,
                    qmkName: "⇧ \(decoded.qmkName)",
                    category: decoded.category,
                    layerAction: decoded.layerAction
                )
            }
        }
        return decoded
    }

    /// QMK 5-bit modifier encoding: bit 0=CTL, bit 1=SFT, bit 2=ALT, bit 3=GUI, bit 4=Right-side
    public static func formatModBits(_ mods: UInt8) -> String {
        let low = mods & 0x0F
        if low == 0x0F { return "✦" } // Hyper
        if low == 0x07 { return "◆" } // Meh
        var parts = ""
        if (low & 0x01) != 0 { parts += "⌃" }
        if (low & 0x02) != 0 { parts += "⇧" }
        if (low & 0x04) != 0 { parts += "⌥" }
        if (low & 0x08) != 0 { parts += "⌘" }
        return parts.isEmpty ? "MOD" : parts
    }

    private static func formatModMacro(_ mods: UInt8) -> String {
        let right = (mods & 0x10) != 0
        let prefix = right ? "R" : "L"
        var parts: [String] = []
        if (mods & 0x01) != 0 { parts.append("\(prefix)CTL") }
        if (mods & 0x02) != 0 { parts.append("\(prefix)SFT") }
        if (mods & 0x04) != 0 { parts.append("\(prefix)ALT") }
        if (mods & 0x08) != 0 { parts.append("\(prefix)GUI") }
        return parts.isEmpty ? "MOD" : parts.joined(separator: "+")
    }

    // MARK: - String Keycode Parser (for .vil / QMK keymap.json / VIA JSON backups)

    /// Parses a QMK/Vial string keycode (e.g. `"KC_A"`, `"MO(1)"`, `"LT(2,KC_SPC)"`, `"LGUI_T(KC_A)"`, `"0x5221"`)
    /// into a modern-v6 16-bit QMK keycode.
    public static func parseString(_ raw: String) -> UInt16 {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty || s == "KC_NO" || s == "XXXXXXX" || s == "NO" { return 0x0000 }
        if s == "KC_TRNS" || s == "KC_TRANSPARENT" || s == "_______" || s == "TRNS" { return 0x0001 }

        // Hex literal
        if s.hasPrefix("0x") || s.hasPrefix("0X"), let val = UInt16(s.dropFirst(2), radix: 16) {
            return val
        }

        // Parameterized macros: FUNC(arg1, arg2?)
        if let openIdx = s.firstIndex(of: "("), s.hasSuffix(")") {
            let fn = String(s[..<openIdx]).uppercased()
            let inner = String(s[s.index(after: openIdx)..<s.index(before: s.endIndex)])
            let args = splitTopLevelArgs(inner)

            switch fn {
            case "MO":
                if let l = Int(args[0]) { return 0x5220 | UInt16(l & 0x1F) }
            case "TG":
                if let l = Int(args[0]) { return 0x5260 | UInt16(l & 0x1F) }
            case "TO":
                if let l = Int(args[0]) { return 0x5200 | UInt16(l & 0x1F) }
            case "DF":
                if let l = Int(args[0]) { return 0x5240 | UInt16(l & 0x1F) }
            case "OSL":
                if let l = Int(args[0]) { return 0x5280 | UInt16(l & 0x1F) }
            case "TT":
                if let l = Int(args[0]) { return 0x52C0 | UInt16(l & 0x1F) }
            case "LT":
                if args.count == 2, let l = Int(args[0]) {
                    let kc = parseString(args[1]) & 0x00FF
                    return 0x4000 | (UInt16(l & 0x0F) << 8) | kc
                }
            case "LM":
                if args.count == 2, let l = Int(args[0]) {
                    let mod = parseModBits(args[1])
                    return 0x5000 | (UInt16(l & 0x0F) << 5) | UInt16(mod & 0x1F)
                }
            case "MT":
                if args.count == 2 {
                    let mod = parseModBits(args[0])
                    let kc = parseString(args[1]) & 0x00FF
                    return 0x2000 | (UInt16(mod & 0x1F) << 8) | kc
                }
            case "LCTL_T", "CTL_T":
                return 0x2000 | (0x01 << 8) | (parseString(args[0]) & 0xFF)
            case "LSFT_T", "SFT_T":
                return 0x2000 | (0x02 << 8) | (parseString(args[0]) & 0xFF)
            case "LALT_T", "ALT_T", "LOPT_T":
                return 0x2000 | (0x04 << 8) | (parseString(args[0]) & 0xFF)
            case "LGUI_T", "GUI_T", "LCMD_T", "CMD_T":
                return 0x2000 | (0x08 << 8) | (parseString(args[0]) & 0xFF)
            case "RCTL_T":
                return 0x2000 | (0x11 << 8) | (parseString(args[0]) & 0xFF)
            case "RSFT_T":
                return 0x2000 | (0x12 << 8) | (parseString(args[0]) & 0xFF)
            case "RALT_T", "ROPT_T":
                return 0x2000 | (0x14 << 8) | (parseString(args[0]) & 0xFF)
            case "RGUI_T", "RCMD_T":
                return 0x2000 | (0x18 << 8) | (parseString(args[0]) & 0xFF)
            case "LCTL", "C":
                return 0x0100 | (parseString(args[0]) & 0xFF)
            case "LSFT", "S":
                return 0x0200 | (parseString(args[0]) & 0xFF)
            case "LALT", "A", "LOPT":
                return 0x0400 | (parseString(args[0]) & 0xFF)
            case "LGUI", "G", "LCMD":
                return 0x0800 | (parseString(args[0]) & 0xFF)
            case "LCS":
                return 0x0300 | (parseString(args[0]) & 0xFF)
            case "LCA":
                return 0x0500 | (parseString(args[0]) & 0xFF)
            case "LSA":
                return 0x0600 | (parseString(args[0]) & 0xFF)
            case "MEH":
                return 0x0700 | (parseString(args[0]) & 0xFF)
            case "HYPR":
                return 0x0F00 | (parseString(args[0]) & 0xFF)
            case "OSM":
                return 0x52A0 | UInt16(parseModBits(args[0]) & 0x1F)
            case "TD":
                if let idx = Int(args[0]) { return 0x5700 | UInt16(idx & 0xFF) }
            default:
                // LT0(kc)..LT15(kc) shorthand used in Vial .vil files!
                if fn.hasPrefix("LT"), let l = Int(fn.dropFirst(2)), !args.isEmpty {
                    let kc = parseString(args[0]) & 0x00FF
                    return 0x4000 | (UInt16(l & 0x0F) << 8) | kc
                }
            }
        }

        // Shifted symbol aliases (KC_EXLM, KC_AT, etc.)
        if let shifted = shiftedAliasTable[s] {
            return shifted
        }
        // Basic aliases
        if let basic = basicNameTable[s] {
            return basic
        }
        // Single-letter shorthand like "KC_A" or "A"
        let stripped = s.hasPrefix("KC_") ? String(s.dropFirst(3)) : s
        if stripped.count == 1, let ascii = stripped.unicodeScalars.first?.value {
            if ascii >= 65 && ascii <= 90 { return UInt16(ascii - 65 + 0x04) }
            if ascii >= 49 && ascii <= 57 { return UInt16(ascii - 49 + 0x1E) }
            if ascii == 48 { return 0x27 }
        }
        if stripped.hasPrefix("F"), let n = Int(stripped.dropFirst()) {
            if (1...12).contains(n) { return UInt16(0x3A + n - 1) }
            if (13...24).contains(n) { return UInt16(0x68 + n - 13) }
        }
        if s.hasPrefix("M"), let idx = Int(s.dropFirst()) {
            return 0x7700 | UInt16(idx & 0xFF)
        }
        if s == "FN_MO13" || s == "TL_LOWR" || s == "QK_TRI_LAYER_LOWER" { return 0x7C77 }
        if s == "FN_MO23" || s == "TL_UPPR" || s == "QK_TRI_LAYER_UPPER" { return 0x7C78 }
        if s == "QK_BOOT" || s == "RESET" { return 0x7C00 }
        if s == "CW_TOGG" { return 0x7C73 }
        if s == "RGB_TOG" || s == "RM_TOGG" { return 0x7820 }
        if s == "RGB_MOD" || s == "RM_NEXT" { return 0x7821 }
        if s == "RGB_RMOD" || s == "RM_PREV" { return 0x7822 }
        if s == "RGB_HUI" || s == "RM_HUEU" { return 0x7823 }
        if s == "RGB_HUD" || s == "RM_HUED" { return 0x7824 }
        if s == "RGB_SAI" || s == "RM_SATU" { return 0x7825 }
        if s == "RGB_SAD" || s == "RM_SATD" { return 0x7826 }
        if s == "RGB_VAI" || s == "RM_VALU" { return 0x7827 }
        if s == "RGB_VAD" || s == "RM_VALD" { return 0x7828 }

        return 0x0000
    }

    private static func splitTopLevelArgs(_ s: String) -> [String] {
        var result: [String] = []
        var depth = 0
        var current = ""
        for ch in s {
            if ch == "(" { depth += 1; current.append(ch) }
            else if ch == ")" { depth -= 1; current.append(ch) }
            else if ch == "," && depth == 0 {
                result.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            result.append(current.trimmingCharacters(in: .whitespaces))
        }
        return result
    }

    private static func parseModBits(_ s: String) -> UInt8 {
        var bits: UInt8 = 0
        let upper = s.uppercased()
        if upper.contains("RCTL") || upper.contains("RSFT") || upper.contains("RALT") || upper.contains("RGUI") {
            bits |= 0x10
        }
        if upper.contains("CTL") { bits |= 0x01 }
        if upper.contains("SFT") { bits |= 0x02 }
        if upper.contains("ALT") || upper.contains("OPT") { bits |= 0x04 }
        if upper.contains("GUI") || upper.contains("CMD") { bits |= 0x08 }
        return bits
    }

    private static let basicNameTable: [String: UInt16] = [
        "KC_ENT": 0x28, "KC_ENTER": 0x28,
        "KC_ESC": 0x29, "KC_ESCAPE": 0x29,
        "KC_BSPC": 0x2A, "KC_BSPACE": 0x2A, "KC_BACKSPACE": 0x2A,
        "KC_TAB": 0x2B,
        "KC_SPC": 0x2C, "KC_SPACE": 0x2C,
        "KC_MINS": 0x2D, "KC_MINUS": 0x2D,
        "KC_EQL": 0x2E, "KC_EQUAL": 0x2E,
        "KC_LBRC": 0x2F, "KC_LBRACKET": 0x2F,
        "KC_RBRC": 0x30, "KC_RBRACKET": 0x30,
        "KC_BSLS": 0x31, "KC_BSLASH": 0x31,
        "KC_SCLN": 0x33, "KC_SCOLON": 0x33,
        "KC_QUOT": 0x34, "KC_QUOTE": 0x34,
        "KC_GRV": 0x35, "KC_GRAVE": 0x35,
        "KC_COMM": 0x36, "KC_COMMA": 0x36,
        "KC_DOT": 0x37,
        "KC_SLSH": 0x38, "KC_SLASH": 0x38,
        "KC_CAPS": 0x39, "KC_CAPSLOCK": 0x39,
        "KC_PSCR": 0x46, "KC_INS": 0x49, "KC_HOME": 0x4A, "KC_PGUP": 0x4B,
        "KC_DEL": 0x4C, "KC_DELETE": 0x4C, "KC_END": 0x4D,
        "KC_PGDN": 0x4E, "KC_PGDOWN": 0x4E,
        "KC_RGHT": 0x4F, "KC_RIGHT": 0x4F,
        "KC_LEFT": 0x50,
        "KC_DOWN": 0x51,
        "KC_UP": 0x52,
        "KC_MUTE": 0xA8, "KC_VOLU": 0xA9, "KC_VOLD": 0xAA,
        "KC_MNXT": 0xAB, "KC_MPRV": 0xAC, "KC_MSTP": 0xAD, "KC_MPLY": 0xAE,
        "KC_BRIU": 0xBD, "KC_BRID": 0xBE,
        "KC_MS_U": 0xCD, "KC_MS_UP": 0xCD, "MS_UP": 0xCD,
        "KC_MS_D": 0xCE, "KC_MS_DOWN": 0xCE, "MS_DOWN": 0xCE,
        "KC_MS_L": 0xCF, "KC_MS_LEFT": 0xCF, "MS_LEFT": 0xCF,
        "KC_MS_R": 0xD0, "KC_MS_RIGHT": 0xD0, "MS_RGHT": 0xD0,
        "KC_BTN1": 0xD1, "KC_MS_BTN1": 0xD1, "MS_BTN1": 0xD1,
        "KC_BTN2": 0xD2, "KC_MS_BTN2": 0xD2, "MS_BTN2": 0xD2,
        "KC_BTN3": 0xD3, "KC_MS_BTN3": 0xD3, "MS_BTN3": 0xD3,
        "KC_WH_U": 0xD9, "KC_MS_WH_UP": 0xD9, "MS_WHLU": 0xD9,
        "KC_WH_D": 0xDA, "KC_MS_WH_DOWN": 0xDA, "MS_WHLD": 0xDA,
        "KC_WH_L": 0xDB, "KC_MS_WH_LEFT": 0xDB, "MS_WHLL": 0xDB,
        "KC_WH_R": 0xDC, "KC_MS_WH_RIGHT": 0xDC, "MS_WHLR": 0xDC,
        "KC_LCTL": 0xE0, "KC_LCTRL": 0xE0,
        "KC_LSFT": 0xE1, "KC_LSHIFT": 0xE1,
        "KC_LALT": 0xE2, "KC_LOPT": 0xE2,
        "KC_LGUI": 0xE3, "KC_LCMD": 0xE3,
        "KC_RCTL": 0xE4, "KC_RCTRL": 0xE4,
        "KC_RSFT": 0xE5, "KC_RSHIFT": 0xE5,
        "KC_RALT": 0xE6, "KC_ROPT": 0xE6,
        "KC_RGUI": 0xE7, "KC_RCMD": 0xE7
    ]

    private static let shiftedAliasTable: [String: UInt16] = [
        "KC_EXLM": 0x021E, "KC_AT": 0x021F, "KC_HASH": 0x0220, "KC_DLR": 0x0221,
        "KC_PERC": 0x0222, "KC_CIRC": 0x0223, "KC_AMPR": 0x0224, "KC_ASTR": 0x0225,
        "KC_LPRN": 0x0226, "KC_RPRN": 0x0227, "KC_UNDS": 0x022D, "KC_PLUS": 0x022E,
        "KC_LCBR": 0x022F, "KC_RCBR": 0x0230, "KC_PIPE": 0x0231, "KC_COLN": 0x0233,
        "KC_DQUO": 0x0234, "KC_DQT": 0x0234, "KC_TILD": 0x0235, "KC_LT": 0x0236,
        "KC_LABK": 0x0236, "KC_GT": 0x0237, "KC_RABK": 0x0237, "KC_QUES": 0x0238
    ]
}
