import Foundation

/// A physical switch coordinate in the QMK matrix.
public struct MatrixPos: Hashable, Codable, Sendable {
    public let row: Int
    public let col: Int

    public init(row: Int, col: Int) {
        self.row = row
        self.col = col
    }
}

/// Physical keycap geometry in standard key units (1u = 1 keycap width/height).
public struct PhysicalKey: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let matrix: MatrixPos
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    /// Rotation angle in degrees (KLE convention: clockwise around `(rx, ry)`).
    public let rotation: Double
    public let rx: Double
    public let ry: Double
    /// True for the 4 optional inner extra keys on Corne v4 Standard.
    public let isExtra: Bool

    public init(
        matrix: MatrixPos,
        x: Double,
        y: Double,
        width: Double = 1.0,
        height: Double = 1.0,
        rotation: Double = 0,
        rx: Double = 0,
        ry: Double = 0,
        isExtra: Bool = false
    ) {
        self.id = "\(matrix.row),\(matrix.col)"
        self.matrix = matrix
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.rotation = rotation
        self.rx = rx
        self.ry = ry
        self.isExtra = isExtra
    }
}

/// Complete physical geometry + matrix dimensions for a keyboard.
public struct KeyboardLayout: Equatable, Codable, Sendable {
    public let name: String
    public let rows: Int
    public let cols: Int
    public let keys: [PhysicalKey]

    public init(name: String, rows: Int, cols: Int, keys: [PhysicalKey]) {
        self.name = name
        self.rows = rows
        self.cols = cols
        self.keys = keys
    }

    /// Computes tight bounding box in key units, accounting for rotated keys.
    public var bounds: (minX: Double, minY: Double, maxX: Double, maxY: Double) {
        Self.bounds(for: keys)
    }

    /// Computes tight bounding box in key units for an arbitrary subset of keys (e.g., visible keys).
    public static func bounds(for keys: [PhysicalKey]) -> (minX: Double, minY: Double, maxX: Double, maxY: Double) {
        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude

        for key in keys {
            let corners = [
                (key.x, key.y),
                (key.x + key.width, key.y),
                (key.x, key.y + key.height),
                (key.x + key.width, key.y + key.height)
            ]
            let rad = key.rotation * .pi / 180.0
            let cosA = cos(rad)
            let sinA = sin(rad)
            for (cx, cy) in corners {
                let dx = cx - key.rx
                let dy = cy - key.ry
                let px = key.rx + dx * cosA - dy * sinA
                let py = key.ry + dx * sinA + dy * cosA
                minX = min(minX, px)
                minY = min(minY, py)
                maxX = max(maxX, px)
                maxY = max(maxY, py)
            }
        }
        if !minX.isFinite { return (0, 0, 14, 4.5) }
        return (minX, minY, maxX, maxY)
    }

    /// Returns a copy with right-half columns flipped (useful if a custom VIA build wires right-half cols 0..5 vs 5..0).
    public func withMirroredRightHalfCols() -> KeyboardLayout {
        let halfRow = rows / 2
        let remapped = keys.map { key -> PhysicalKey in
            guard key.matrix.row >= halfRow else { return key }
            // Keep col 6 (extra keys) intact; mirror 0..5
            let newCol: Int
            if key.matrix.col < 6 {
                newCol = 5 - key.matrix.col
            } else {
                newCol = key.matrix.col
            }
            return PhysicalKey(
                matrix: MatrixPos(row: key.matrix.row, col: newCol),
                x: key.x,
                y: key.y,
                width: key.width,
                height: key.height,
                rotation: key.rotation,
                rx: key.rx,
                ry: key.ry,
                isExtra: key.isExtra
            )
        }
        return KeyboardLayout(name: name, rows: rows, cols: cols, keys: remapped)
    }
}

public enum LayoutPreset: String, CaseIterable, Codable, Sendable {
    case corneV4Standard46 = "corne_v4_std_46"
    case corneV4Standard42 = "corne_v4_std_42"
    case corneV4Mini40 = "corne_v4_mini_40"
    case corneLegacy42 = "corne_legacy_42"

    public var displayName: String {
        switch self {
        case .corneV4Standard46: return "Corne v4 Standard (46-key, 8×7)"
        case .corneV4Standard42: return "Corne v4 Standard (42-key, hide extras)"
        case .corneV4Mini40: return "Corne v4 Mini (40-key, 5-col)"
        case .corneLegacy42: return "Corne v1–v3 (42-key, 8×6)"
        }
    }

    public func buildLayout() -> KeyboardLayout {
        switch self {
        case .corneV4Standard46:
            return CorneLayouts.corneV4Standard(includeExtras: true)
        case .corneV4Standard42:
            return CorneLayouts.corneV4Standard(includeExtras: false)
        case .corneV4Mini40:
            return CorneLayouts.corneV4Mini()
        case .corneLegacy42:
            return CorneLayouts.corneLegacy42()
        }
    }
}

/// Built-in ergonomic Corne physical geometries + demo keymap.
public enum CorneLayouts {

    /// Authentic Corne v4 / v4.1 Standard (`crkbd/rev4_1/standard`, 8×7 matrix).
    /// Left half: rows 0..3, cols 0..5 + extra inner (0,6), (1,6) + thumbs (3,3), (3,4), (3,5).
    /// Right half: rows 4..7, cols 5..0 + extra inner (4,6), (5,6) + thumbs (7,5), (7,4), (7,3).
    public static func corneV4Standard(includeExtras: Bool = true) -> KeyboardLayout {
        var keys: [PhysicalKey] = []

        // Column vertical stagger in keycap units (classic Corne ergonomic curve)
        // Outer, Pinky, Ring, Middle, Index, Inner
        let leftStagger: [Double] = [0.38, 0.38, 0.16, 0.0, 0.16, 0.28]
        let gap: Double = includeExtras ? 3.2 : 2.1
        let rightStartX: Double = 6.0 + gap

        // Left 3x6 grid
        for row in 0..<3 {
            for col in 0..<6 {
                keys.append(PhysicalKey(
                    matrix: MatrixPos(row: row, col: col),
                    x: Double(col),
                    y: Double(row) + leftStagger[col]
                ))
            }
        }

        // Left extra inner keys (0,6) and (1,6)
        if includeExtras {
            keys.append(PhysicalKey(matrix: MatrixPos(row: 0, col: 6), x: 6.15, y: 0.65, isExtra: true))
            keys.append(PhysicalKey(matrix: MatrixPos(row: 1, col: 6), x: 6.15, y: 1.65, isExtra: true))
        }

        // Left 3 thumb keys (3,3), (3,4), (3,5) with gentle fan
        keys.append(PhysicalKey(matrix: MatrixPos(row: 3, col: 3), x: 3.55, y: 3.45, width: 1.0, height: 1.0, rotation: 6, rx: 3.55, ry: 3.45))
        keys.append(PhysicalKey(matrix: MatrixPos(row: 3, col: 4), x: 4.65, y: 3.60, width: 1.0, height: 1.0, rotation: 15, rx: 4.65, ry: 3.60))
        keys.append(PhysicalKey(matrix: MatrixPos(row: 3, col: 5), x: 5.82, y: 3.68, width: 1.0, height: 1.45, rotation: 26, rx: 5.82, ry: 3.68))

        // Right extra inner keys (4,6) and (5,6)
        if includeExtras {
            keys.append(PhysicalKey(matrix: MatrixPos(row: 4, col: 6), x: rightStartX - 1.15, y: 0.65, isExtra: true))
            keys.append(PhysicalKey(matrix: MatrixPos(row: 5, col: 6), x: rightStartX - 1.15, y: 1.65, isExtra: true))
        }

        // Right 3x6 grid (columns mirrored: visual left-to-right is matrix col 5 down to 0)
        for row in 0..<3 {
            for visualCol in 0..<6 {
                let matrixCol = 5 - visualCol
                let stagger = leftStagger[5 - visualCol]
                keys.append(PhysicalKey(
                    matrix: MatrixPos(row: row + 4, col: matrixCol),
                    x: rightStartX + Double(visualCol),
                    y: Double(row) + stagger
                ))
            }
        }

        // Right 3 thumb keys (7,5), (7,4), (7,3) mirrored left-to-right
        keys.append(PhysicalKey(matrix: MatrixPos(row: 7, col: 5), x: rightStartX - 0.82, y: 3.68, width: 1.0, height: 1.45, rotation: -26, rx: rightStartX + 0.18, ry: 3.68))
        keys.append(PhysicalKey(matrix: MatrixPos(row: 7, col: 4), x: rightStartX + 0.35, y: 3.60, width: 1.0, height: 1.0, rotation: -15, rx: rightStartX + 1.35, ry: 3.60))
        keys.append(PhysicalKey(matrix: MatrixPos(row: 7, col: 3), x: rightStartX + 1.45, y: 3.45, width: 1.0, height: 1.0, rotation: -6, rx: rightStartX + 2.45, ry: 3.45))

        return KeyboardLayout(
            name: includeExtras ? "Corne v4 Standard" : "Corne v4 Standard (42-key)",
            rows: 8,
            cols: 7,
            keys: keys
        )
    }

    public static func corneV4Mini() -> KeyboardLayout {
        var keys: [PhysicalKey] = []
        let stagger: [Double] = [0.38, 0.16, 0.0, 0.16, 0.28]
        let gap: Double = 3.0
        let rightStartX: Double = 5.0 + gap

        for row in 0..<3 {
            for col in 0..<5 {
                keys.append(PhysicalKey(matrix: MatrixPos(row: row, col: col + 1), x: Double(col), y: Double(row) + stagger[col]))
            }
        }
        keys.append(PhysicalKey(matrix: MatrixPos(row: 0, col: 6), x: 5.15, y: 0.65, isExtra: true))
        keys.append(PhysicalKey(matrix: MatrixPos(row: 1, col: 6), x: 5.15, y: 1.65, isExtra: true))

        keys.append(PhysicalKey(matrix: MatrixPos(row: 3, col: 3), x: 2.55, y: 3.45, rotation: 6, rx: 2.55, ry: 3.45))
        keys.append(PhysicalKey(matrix: MatrixPos(row: 3, col: 4), x: 3.65, y: 3.60, rotation: 15, rx: 3.65, ry: 3.60))
        keys.append(PhysicalKey(matrix: MatrixPos(row: 3, col: 5), x: 4.82, y: 3.68, height: 1.45, rotation: 26, rx: 4.82, ry: 3.68))

        keys.append(PhysicalKey(matrix: MatrixPos(row: 4, col: 6), x: rightStartX - 1.15, y: 0.65, isExtra: true))
        keys.append(PhysicalKey(matrix: MatrixPos(row: 5, col: 6), x: rightStartX - 1.15, y: 1.65, isExtra: true))

        for row in 0..<3 {
            for visualCol in 0..<5 {
                let matrixCol = 5 - visualCol
                keys.append(PhysicalKey(matrix: MatrixPos(row: row + 4, col: matrixCol), x: rightStartX + Double(visualCol), y: Double(row) + stagger[4 - visualCol]))
            }
        }
        keys.append(PhysicalKey(matrix: MatrixPos(row: 7, col: 5), x: rightStartX - 0.82, y: 3.68, height: 1.45, rotation: -26, rx: rightStartX + 0.18, ry: 3.68))
        keys.append(PhysicalKey(matrix: MatrixPos(row: 7, col: 4), x: rightStartX + 0.35, y: 3.60, rotation: -15, rx: rightStartX + 1.35, ry: 3.60))
        keys.append(PhysicalKey(matrix: MatrixPos(row: 7, col: 3), x: rightStartX + 1.45, y: 3.45, rotation: -6, rx: rightStartX + 2.45, ry: 3.45))

        return KeyboardLayout(name: "Corne v4 Mini", rows: 8, cols: 7, keys: keys)
    }

    public static func corneLegacy42() -> KeyboardLayout {
        let base = corneV4Standard(includeExtras: false)
        return KeyboardLayout(name: "Corne v1–v3", rows: 8, cols: 6, keys: base.keys)
    }

    /// A realistic 4-layer Corne v4 Standard demo keymap for previewing before a keyboard is plugged in.
    public static func demoKeymap() -> [[[UInt16]]] {
        let p = KeycodeDecoder.parseString
        func blankLayer() -> [[UInt16]] {
            Array(repeating: Array(repeating: UInt16(0), count: 7), count: 8)
        }

        // Layer 0: Base QWERTY
        var l0 = blankLayer()
        let l0Left: [[String]] = [
            ["KC_TAB", "KC_Q", "KC_W", "KC_E", "KC_R", "KC_T", "KC_MUTE"],
            ["KC_ESC", "KC_A", "KC_S", "KC_D", "KC_F", "KC_G", "KC_MPLY"],
            ["KC_LSFT", "KC_Z", "KC_X", "KC_C", "KC_V", "KC_B", "KC_NO"],
            ["KC_NO", "KC_NO", "KC_NO", "KC_LGUI", "MO(1)", "KC_SPC", "KC_NO"]
        ]
        // Right rows stored in matrix order (col 0 = rightmost, col 5 = inner)
        let l0RightVisual: [[String]] = [
            ["KC_Y", "KC_U", "KC_I", "KC_O", "KC_P", "KC_BSPC"],
            ["KC_H", "KC_J", "KC_K", "KC_L", "KC_SCLN", "KC_QUOT"],
            ["KC_N", "KC_M", "KC_COMM", "KC_DOT", "KC_SLSH", "KC_RSFT"]
        ]
        for r in 0..<4 { for c in 0..<7 { l0[r][c] = p(l0Left[r][c]) } }
        for r in 0..<3 {
            for vc in 0..<6 { l0[r + 4][5 - vc] = p(l0RightVisual[r][vc]) }
        }
        l0[4][6] = p("KC_VOLU")
        l0[5][6] = p("KC_VOLD")
        l0[7][5] = p("KC_ENT")
        l0[7][4] = p("MO(2)")
        l0[7][3] = p("KC_RALT")

        // Layer 1: Lower (Numbers & Navigation)
        var l1 = blankLayer()
        let l1Left: [[String]] = [
            ["KC_TAB", "KC_1", "KC_2", "KC_3", "KC_4", "KC_5", "KC_TRNS"],
            ["KC_LCTL", "KC_TRNS", "KC_TRNS", "KC_TRNS", "KC_TRNS", "KC_TRNS", "KC_TRNS"],
            ["KC_LSFT", "KC_TRNS", "KC_TRNS", "KC_TRNS", "KC_TRNS", "KC_TRNS", "KC_NO"],
            ["KC_NO", "KC_NO", "KC_NO", "KC_LGUI", "KC_TRNS", "KC_SPC", "KC_NO"]
        ]
        let l1RightVisual: [[String]] = [
            ["KC_6", "KC_7", "KC_8", "KC_9", "KC_0", "KC_BSPC"],
            ["KC_LEFT", "KC_DOWN", "KC_UP", "KC_RGHT", "KC_HOME", "KC_PGUP"],
            ["KC_TRNS", "KC_TRNS", "KC_TRNS", "KC_TRNS", "KC_END", "KC_PGDN"]
        ]
        for r in 0..<4 { for c in 0..<7 { l1[r][c] = p(l1Left[r][c]) } }
        for r in 0..<3 {
            for vc in 0..<6 { l1[r + 4][5 - vc] = p(l1RightVisual[r][vc]) }
        }
        l1[4][6] = p("KC_TRNS"); l1[5][6] = p("KC_TRNS")
        l1[7][5] = p("KC_ENT"); l1[7][4] = p("MO(3)"); l1[7][3] = p("KC_RALT")

        // Layer 2: Raise (Symbols)
        var l2 = blankLayer()
        let l2Left: [[String]] = [
            ["KC_GRV", "KC_EXLM", "KC_AT", "KC_HASH", "KC_DLR", "KC_PERC", "KC_TRNS"],
            ["KC_LCTL", "KC_TRNS", "KC_TRNS", "KC_TRNS", "KC_TRNS", "KC_TRNS", "KC_TRNS"],
            ["KC_LSFT", "KC_TRNS", "KC_TRNS", "KC_TRNS", "KC_TRNS", "KC_TRNS", "KC_NO"],
            ["KC_NO", "KC_NO", "KC_NO", "KC_LGUI", "MO(3)", "KC_SPC", "KC_NO"]
        ]
        let l2RightVisual: [[String]] = [
            ["KC_CIRC", "KC_AMPR", "KC_ASTR", "KC_LPRN", "KC_RPRN", "KC_DEL"],
            ["KC_MINS", "KC_EQL", "KC_LBRC", "KC_RBRC", "KC_BSLS", "KC_GRV"],
            ["KC_UNDS", "KC_PLUS", "KC_LCBR", "KC_RCBR", "KC_PIPE", "KC_TILD"]
        ]
        for r in 0..<4 { for c in 0..<7 { l2[r][c] = p(l2Left[r][c]) } }
        for r in 0..<3 {
            for vc in 0..<6 { l2[r + 4][5 - vc] = p(l2RightVisual[r][vc]) }
        }
        l2[4][6] = p("KC_TRNS"); l2[5][6] = p("KC_TRNS")
        l2[7][5] = p("KC_ENT"); l2[7][4] = p("KC_TRNS"); l2[7][3] = p("KC_RALT")

        // Layer 3: Adjust (Function keys + Media + System)
        var l3 = blankLayer()
        let l3Left: [[String]] = [
            ["KC_F1", "KC_F2", "KC_F3", "KC_F4", "KC_F5", "KC_F6", "RGB_TOG"],
            ["KC_TRNS", "KC_BRID", "KC_BRIU", "KC_MPRV", "KC_MPLY", "KC_MNXT", "KC_TRNS"],
            ["KC_TRNS", "KC_TRNS", "KC_TRNS", "KC_VOLD", "KC_MUTE", "KC_VOLU", "KC_NO"],
            ["KC_NO", "KC_NO", "KC_NO", "KC_TRNS", "KC_TRNS", "KC_TRNS", "KC_NO"]
        ]
        let l3RightVisual: [[String]] = [
            ["KC_F7", "KC_F8", "KC_F9", "KC_F10", "KC_F11", "KC_F12"],
            ["KC_TRNS", "KC_TRNS", "KC_TRNS", "KC_TRNS", "KC_TRNS", "QK_BOOT"],
            ["KC_TRNS", "KC_TRNS", "KC_TRNS", "KC_TRNS", "KC_TRNS", "CW_TOGG"]
        ]
        for r in 0..<4 { for c in 0..<7 { l3[r][c] = p(l3Left[r][c]) } }
        for r in 0..<3 {
            for vc in 0..<6 { l3[r + 4][5 - vc] = p(l3RightVisual[r][vc]) }
        }
        l3[4][6] = p("KC_TRNS"); l3[5][6] = p("KC_TRNS")
        l3[7][5] = p("KC_TRNS"); l3[7][4] = p("KC_TRNS"); l3[7][3] = p("KC_TRNS")

        return [l0, l1, l2, l3]
    }
}

// MARK: - Vial / VIA KLE JSON Definition Parser & .vil Keymap Importer

public enum KeyboardDefinitionParser {

    /// Parses a Vial/VIA JSON definition (such as the decompressed `vial.json` from a Vial keyboard
    /// or a VIA sideload JSON) into a `KeyboardLayout`.
    public static func parseVIAOrVialDefinition(_ data: Data) throws -> KeyboardLayout {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "CorneViz", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid JSON root"])
        }

        let name = (root["name"] as? String) ?? "QMK Keyboard"
        guard let matrix = root["matrix"] as? [String: Any],
              let rows = matrix["rows"] as? Int,
              let cols = matrix["cols"] as? Int,
              let layouts = root["layouts"] as? [String: Any],
              let keymapRows = layouts["keymap"] as? [Any] else {
            throw NSError(domain: "CorneViz", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing matrix or layouts.keymap in definition JSON"])
        }

        let keys = parseKLE(keymapRows, rows: rows, cols: cols)
        guard !keys.isEmpty else {
            throw NSError(domain: "CorneViz", code: 3, userInfo: [NSLocalizedDescriptionKey: "No valid matrix keys found in KLE layout"])
        }
        return KeyboardLayout(name: name, rows: rows, cols: cols, keys: keys)
    }

    /// Parses a Keyboard Layout Editor (KLE) JSON array as used in VIA/Vial definitions.
    public static func parseKLE(_ rowsArray: [Any], rows: Int, cols: Int) -> [PhysicalKey] {
        var result: [PhysicalKey] = []
        var seenMatrix = Set<MatrixPos>()

        var curX: Double = 0
        var curY: Double = 0
        var rotation: Double = 0
        var rx: Double = 0
        var ry: Double = 0

        for item in rowsArray {
            // Top-level metadata dict (ignored)
            guard let rowElements = item as? [Any] else { continue }

            var nextW: Double = 1.0
            var nextH: Double = 1.0
            var isDecal = false

            for elem in rowElements {
                if let props = elem as? [String: Any] {
                    if let r = asDouble(props["r"]) { rotation = r }
                    if let newRx = asDouble(props["rx"]) {
                        rx = newRx
                        curX = rx
                        curY = ry
                    }
                    if let newRy = asDouble(props["ry"]) {
                        ry = newRy
                        curX = rx
                        curY = ry
                    }
                    if let dx = asDouble(props["x"]) { curX += dx }
                    if let dy = asDouble(props["y"]) { curY += dy }
                    if let w = asDouble(props["w"]) { nextW = w }
                    if let h = asDouble(props["h"]) { nextH = h }
                    if let d = props["d"] as? Bool { isDecal = d }
                } else if let label = elem as? String {
                    defer {
                        curX += nextW
                        nextW = 1.0
                        nextH = 1.0
                        isDecal = false
                    }
                    guard !isDecal else { continue }

                    // VIA/Vial KLE labels:
                    // Top-left label is "row,col".
                    // Optional bottom-right (after multiple \n) is "option,choice" (e.g. "0,1").
                    // Optional encoder label has "e" (e.g. "0,0\n\n\n\n\n\n\n\n\ne") -> skip encoders.
                    let lines = label.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                    if lines.count >= 10 && lines[9].trimmingCharacters(in: .whitespaces).lowercased() == "e" {
                        continue
                    }
                    // Skip alternate layout options (choice != 0) if present on line index 3 or last
                    if lines.count >= 4 {
                        let optParts = lines[3].split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                        if optParts.count == 2 && optParts[1] != 0 {
                            continue
                        }
                    }

                    let coords = lines[0].split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                    guard coords.count == 2 else { continue }
                    let pos = MatrixPos(row: coords[0], col: coords[1])
                    guard pos.row >= 0 && pos.row < rows && pos.col >= 0 && pos.col < cols else { continue }
                    guard !seenMatrix.contains(pos) else { continue }
                    seenMatrix.insert(pos)

                    result.append(PhysicalKey(
                        matrix: pos,
                        x: curX,
                        y: curY,
                        width: nextW,
                        height: nextH,
                        rotation: rotation,
                        rx: rx,
                        ry: ry,
                        isExtra: false
                    ))
                }
            }

            curY += 1.0
            curX = rx
        }

        return result
    }

    /// Parses a Vial `.vil` backup file (`layout` 3D array `[layer][row][col]`) into `[layer][row][col]` UInt16 keycodes.
    public static func parseVilKeymap(_ data: Data) throws -> [[[UInt16]]] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let layout = root["layout"] as? [[[Any]]] else {
            throw NSError(domain: "CorneViz", code: 10, userInfo: [NSLocalizedDescriptionKey: "Not a valid Vial .vil file (missing 'layout' 3D array)"])
        }

        return layout.map { layer in
            layer.map { row in
                row.map { cell -> UInt16 in
                    if let s = cell as? String {
                        return KeycodeDecoder.parseString(s)
                    } else if let n = cell as? Int {
                        return UInt16(clamping: n)
                    }
                    return 0
                }
            }
        }
    }

    private static func asDouble(_ val: Any?) -> Double? {
        if let d = val as? Double { return d }
        if let i = val as? Int { return Double(i) }
        if let n = val as? NSNumber { return n.doubleValue }
        return nil
    }
}
