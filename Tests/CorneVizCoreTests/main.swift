import Foundation
import CorneVizCore

var passed = 0
var failed = 0

func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #file, line: Int = #line) {
    if condition() {
        passed += 1
    } else {
        failed += 1
        print("FAIL [\(URL(fileURLWithPath: file).lastPathComponent):\(line)] \(message)")
    }
}

func runTest(_ name: String, _ body: () throws -> Void) {
    do {
        try body()
        print("  ✓ \(name)")
    } catch {
        failed += 1
        print("  ✗ \(name): threw \(error)")
    }
}

print("Running CorneVizCore tests...")

runTest("Modern v6 & Legacy v5 keycode decoding") {
    expect(KeycodeDecoder.decode(0x0004).primary == "A", "KC_A")
    expect(KeycodeDecoder.decode(0x0226).primary == "(", "LSFT(KC_9) -> (")
    expect(KeycodeDecoder.decode(0x00E3).primary == "⌘", "KC_LGUI -> ⌘")

    // Modern v6
    let mo1Modern = KeycodeDecoder.decode(0x5221, version: .modernV6)
    expect(mo1Modern.layerAction == .momentary(1), "modern MO(1)")
    expect(mo1Modern.primary == "MO 1", "modern MO(1) label")

    let tg2Modern = KeycodeDecoder.decode(0x5262, version: .modernV6)
    expect(tg2Modern.layerAction == .toggle(2), "modern TG(2)")

    let mtGuiA = KeycodeDecoder.decode(0x2804, version: .modernV6)
    expect(mtGuiA.primary == "A" && mtGuiA.secondary == "⌘", "modern LGUI_T(KC_A)")

    // Legacy v5
    let mo1Legacy = KeycodeDecoder.decode(0x5101, version: .legacyV5)
    expect(mo1Legacy.layerAction == .momentary(1), "legacy MO(1)")

    let tg2Legacy = KeycodeDecoder.decode(0x5302, version: .legacyV5)
    expect(tg2Legacy.layerAction == .toggle(2), "legacy TG(2)")

    let mtGuiALegacy = KeycodeDecoder.decode(0x6804, version: .legacyV5)
    expect(mtGuiALegacy.primary == "A" && mtGuiALegacy.secondary == "⌘", "legacy LGUI_T(KC_A)")

    // LT(2, KC_SPC)
    let lt2Spc = KeycodeDecoder.decode(0x422C, version: .modernV6)
    expect(lt2Spc.layerAction == .layerTap(2, 0x2C), "LT(2, KC_SPC) action")
    expect(lt2Spc.primary == "␣" && lt2Spc.secondary == "L2", "LT(2, KC_SPC) legends")
}

runTest("QMK / Vial string keycode parser") {
    expect(KeycodeDecoder.parseString("KC_A") == 0x0004, "KC_A")
    expect(KeycodeDecoder.parseString("MO(1)") == 0x5221, "MO(1)")
    expect(KeycodeDecoder.parseString("TG(2)") == 0x5262, "TG(2)")
    expect(KeycodeDecoder.parseString("LT(1, KC_SPC)") == 0x412C, "LT(1, KC_SPC)")
    expect(KeycodeDecoder.parseString("LT2(KC_ENT)") == 0x4228, "LT2(KC_ENT)")
    expect(KeycodeDecoder.parseString("LGUI_T(KC_A)") == 0x2804, "LGUI_T(KC_A)")
    expect(KeycodeDecoder.parseString("KC_TRNS") == 0x0001, "KC_TRNS")
    expect(KeycodeDecoder.parseString("KC_EXLM") == 0x021E, "KC_EXLM")
}

runTest("LayerTracker momentary, Tri-Layer, and KC_TRNS resolution") {
    let tracker = LayerTracker()
    tracker.triLayerEnabled = true
    tracker.loadKeymap(CorneLayouts.demoKeymap(), version: .modernV6)

    expect(tracker.activeLayer == 0, "starts on base layer 0")

    let mo1Pos = MatrixPos(row: 3, col: 4)
    let mo2Pos = MatrixPos(row: 7, col: 4)
    expect(tracker.updateMatrix([mo1Pos]) == 1, "holding MO(1) activates layer 1")

    let k1 = tracker.resolveKey(at: MatrixPos(row: 0, col: 1), displayLayer: 1)
    expect(k1.decoded.primary == "1" && k1.inheritedFromLayer == nil, "explicit key on L1")

    let kTrns = tracker.resolveKey(at: MatrixPos(row: 1, col: 1), displayLayer: 1)
    expect(kTrns.decoded.primary == "A" && kTrns.inheritedFromLayer == 0, "KC_TRNS falls through to L0")

    // Hold MO(1) + right thumb (7,4) -> Layer 3
    expect(tracker.updateMatrix([mo1Pos, mo2Pos]) == 3, "chained/tri-layer activates L3")
    expect(tracker.updateMatrix([]) == 0, "release returns to L0")

    // Direct simultaneous MO(1) + MO(2) -> Layer 3
    expect(tracker.updateMatrix([mo1Pos, mo2Pos]) == 3, "simultaneous tri-layer activates L3")
    expect(tracker.updateMatrix([]) == 0, "release returns to L0")
}

runTest("LayerTracker TG toggle and OSL one-shot layer") {
    let p = KeycodeDecoder.parseString
    var l0 = Array(repeating: Array(repeating: UInt16(0), count: 4), count: 2)
    var l1 = l0
    var l2 = l0
    l0[0][0] = p("TG(1)")
    l0[0][1] = p("OSL(2)")
    l0[0][2] = p("KC_A")
    l1[0][0] = p("KC_TRNS")
    l2[0][2] = p("KC_B")

    let tracker = LayerTracker()
    tracker.triLayerEnabled = false
    tracker.loadKeymap([l0, l1, l2], version: .modernV6)

    expect(tracker.updateMatrix([MatrixPos(row: 0, col: 0)]) == 1, "TG(1) press")
    expect(tracker.updateMatrix([]) == 1, "TG(1) stays active after release")
    expect(tracker.updateMatrix([MatrixPos(row: 0, col: 0)]) == 0, "TG(1) second press disables")
    expect(tracker.updateMatrix([]) == 0, "TG(1) off")

    expect(tracker.updateMatrix([MatrixPos(row: 0, col: 1)]) == 2, "OSL(2) press")
    expect(tracker.updateMatrix([]) == 2, "OSL(2) stays active after release")
    expect(tracker.updateMatrix([MatrixPos(row: 0, col: 2)]) == 0, "OSL(2) clears after next key")
}

runTest("Vial/VIA KLE JSON definition parser") {
    let json = """
    {
      "name": "Corne v4 Test",
      "matrix": { "rows": 8, "cols": 7 },
      "layouts": {
        "keymap": [
          ["0,0", "0,1", {"x": 2}, "4,1", "4,0"],
          [{"r": 15, "rx": 3, "ry": 3, "h": 1.5}, "3,5"]
        ]
      }
    }
    """.data(using: .utf8)!

    let layout = try KeyboardDefinitionParser.parseVIAOrVialDefinition(json)
    expect(layout.name == "Corne v4 Test", "layout name")
    expect(layout.rows == 8 && layout.cols == 7, "matrix dims")
    expect(layout.keys.count == 5, "key count")
    expect(layout.keys[4].matrix == MatrixPos(row: 3, col: 5), "rotated thumb matrix")
    expect(abs(layout.keys[4].rotation - 15.0) < 0.001, "rotation angle")
    expect(abs(layout.keys[4].height - 1.5) < 0.001, "height 1.5u")
}

runTest("Corne v4 Standard presets") {
    let std46 = CorneLayouts.corneV4Standard(includeExtras: true)
    expect(std46.keys.count == 46 && std46.rows == 8 && std46.cols == 7, "46-key preset")
    let std42 = CorneLayouts.corneV4Standard(includeExtras: false)
    expect(std42.keys.count == 42, "42-key preset")
}

runTest("Native macOS liblzma Vial alone-stream decompression") {
    let compressed: [UInt8] = [
        93, 0, 0, 128, 0, 255, 255, 255, 255, 255, 255, 255, 255,
        0, 61, 136, 137, 230, 241, 119, 84, 123, 200, 30, 200, 171,
        95, 226, 21, 191, 255, 228, 200, 128, 0
    ]
    let out = try LZMADecoder.decompressAlone(Data(compressed))
    expect(String(data: out, encoding: .utf8) == #"{"ok":true}"#, "LZMA decompressed JSON")
}

runTest("Vial FN_MO13 / FN_MO23 tri-layer keys (v5 & v6)") {
    // Both 0x5F10/0x5F11 and 0x7C77/0x7C78 decode as momentary L1 / L2
    expect(KeycodeDecoder.decode(0x5F10, version: .modernV6).layerAction == .momentary(1), "0x5F10 modern")
    expect(KeycodeDecoder.decode(0x5F11, version: .modernV6).layerAction == .momentary(2), "0x5F11 modern")
    expect(KeycodeDecoder.decode(0x7C77, version: .modernV6).layerAction == .momentary(1), "0x7C77 modern")
    expect(KeycodeDecoder.decode(0x7C78, version: .modernV6).layerAction == .momentary(2), "0x7C78 modern")
    expect(KeycodeDecoder.decode(0x5F10, version: .legacyV5).layerAction == .momentary(1), "0x5F10 legacy")
    expect(KeycodeDecoder.decode(0x5F11, version: .legacyV5).layerAction == .momentary(2), "0x5F11 legacy")

    // Simulate Corne v4 .vil layout: FN_MO13 at (3,4), FN_MO23 at (7,4), KC_TRNS on L1/L2/L3 thumbs
    let p = KeycodeDecoder.parseString
    var layers = (0..<4).map { _ in Array(repeating: Array(repeating: UInt16(0), count: 7), count: 8) }
    layers[0][3][4] = p("FN_MO13")
    layers[0][7][4] = p("FN_MO23")
    for l in 1..<4 {
        layers[l][3][4] = p("KC_TRNS")
        layers[l][7][4] = p("KC_TRNS")
    }
    layers[3][4][6] = p("KC_BTN1")
    layers[1][6][4] = p("KC_PGDOWN")

    let tracker = LayerTracker()
    tracker.triLayerEnabled = true
    tracker.loadKeymap(layers, version: .modernV6)

    let lThumb = MatrixPos(row: 3, col: 4)
    let rThumb = MatrixPos(row: 7, col: 4)

    expect(tracker.updateMatrix([lThumb]) == 1, "FN_MO13 -> Layer 1")
    expect(tracker.resolveKey(at: MatrixPos(row: 6, col: 4), displayLayer: 1).decoded.primary == "PGDN", "KC_PGDOWN legend")
    expect(tracker.updateMatrix([lThumb, rThumb]) == 3, "FN_MO13 + FN_MO23 -> Layer 3")
    expect(tracker.resolveKey(at: MatrixPos(row: 4, col: 6), displayLayer: 3).decoded.primary == "BTN1", "KC_BTN1 legend")
    expect(tracker.updateMatrix([rThumb]) == 2, "release FN_MO13 -> Layer 2")
    expect(tracker.updateMatrix([]) == 0, "release FN_MO23 -> Base 0")
}

runTest("Live Shift modifier swaps punctuation & numbers to shifted symbols") {
    let tracker = LayerTracker()
    tracker.loadKeymap(CorneLayouts.demoKeymap(), version: .modernV6)

    // Base layer: (2,0) is KC_LSFT, (6,3) is KC_COMM (","), (6,2) is KC_DOT ("."), (6,1) is KC_SLSH ("/")
    let lsftPos = MatrixPos(row: 2, col: 0)
    let commPos = MatrixPos(row: 6, col: 3)
    let dotPos = MatrixPos(row: 6, col: 2)
    let slshPos = MatrixPos(row: 6, col: 1)
    let num1Pos = MatrixPos(row: 0, col: 1) // KC_1 on Layer 1
    let mo1Pos = MatrixPos(row: 3, col: 4)

    expect(!tracker.isShiftActive, "shift initially off")
    expect(tracker.resolveKey(at: commPos, displayLayer: 0).decoded.primary == ",", "unshifted comma")

    // Hold KC_LSFT
    _ = tracker.updateMatrix([lsftPos])
    expect(tracker.isShiftActive, "shift active while LSFT held")
    expect(tracker.resolveKey(at: commPos, displayLayer: 0).decoded.primary == "<", "shifted comma -> <")
    expect(tracker.resolveKey(at: dotPos, displayLayer: 0).decoded.primary == ">", "shifted dot -> >")
    expect(tracker.resolveKey(at: slshPos, displayLayer: 0).decoded.primary == "?", "shifted slash -> ?")

    // Hold KC_LSFT + MO(1) -> Layer 1 numbers show shifted symbols (!, @, ...)
    _ = tracker.updateMatrix([lsftPos, mo1Pos])
    expect(tracker.activeLayer == 1 && tracker.isShiftActive, "L1 + shift")
    expect(tracker.resolveKey(at: num1Pos, displayLayer: 1).decoded.primary == "!", "shifted L1 1 -> !")

    // Release shift
    _ = tracker.updateMatrix([])
    expect(!tracker.isShiftActive, "shift released")
    expect(tracker.resolveKey(at: commPos, displayLayer: 0).decoded.primary == ",", "back to comma")
}

print("\nResults: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
