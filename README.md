# CorneViz

A lightweight (~900 KB), zero-dependency native macOS Swift floating HUD that hovers over your windows (including full-screen apps) and shows your **Corne v4** (or any **Vial / VIA**) QMK keybinds live as you switch layers and hold Shift — with **zero firmware flashing required**.

## How It Works (Zero Firmware Changes)
CorneViz talks directly to your keyboard's stock VIA / Vial Raw HID interface (`Usage Page 0xFF60`, `Usage 0x61`) via macOS IOKit:
1. **Auto-downloads your live keymap** straight from EEPROM (`id_dynamic_keymap_get_buffer`).
2. **Auto-downloads your exact physical layout on Vial** (`vial_get_def`, decompressed natively in-process via macOS's built-in `liblzma.5.dylib`) — so it works on Corne v4 and *almost any other Vial keyboard* automatically. For stock VIA boards, built-in **Corne v4 Standard (46/42-key)**, **Corne v4 Mini**, and **Corne v1–v3** presets are included.
3. **Polls the physical switch matrix at ~60 Hz** (`id_switch_matrix_state`) to track active layers (`MO`, `LT`, `TG`, `TO`, `DF`, `TT`, `OSL`, `LM`, `FN_MO13` / `FN_MO23`, `TL_LOWR` / `TL_UPPR`, and Corne Tri-Layer `L1 + L2 → L3`), swap Shift-modified symbols live, and highlight pressed keys in real time.

## Features
- **Always-on-top non-activating HUD** (`NSPanel`) — floats over every macOS Space and full-screen app without stealing keyboard focus.
- **Live Shift-Modified Symbols** — holding Shift (`KC_LSFT`, `KC_RSFT`, Shift Mod-Tap, or Shift Layer-Mod) swaps punctuation & number keys live (`, → <`, `. → >`, `/ → ?`, `; → :`, `1–0 → !–)`, etc.) and shows a `⇧ SHIFT` indicator.
- **Guided Vial Security Unlock** — Vial blocks `id_switch_matrix_state` until unlocked once per plug-in; CorneViz highlights your exact unlock combo keys in amber, polls safely at 200ms with a progress bar, and includes a **Cancel** button (`CMD_VIAL_LOCK`) that restores normal typing immediately.
- **Base Layer Behavior**:
  - *Always Visible*
  - *Dim on Base Layer* (subtle ghost on Layer 0, snaps bright on Layer 1+)
  - *Auto-Hide on Base Layer* (hidden while typing normally, pops up the instant you activate a layer)
- **Click-Through Lock (`⌃⌥⌘L`)** & **Show/Hide Global Shortcut (`⌃⌥⌘K`)** + live **Menu Bar layer badge** (`⌨ L0`, `⌨ L1`, …).
- **Smart `KC_TRNS` Resolution** — keys explicitly mapped on the active layer stand out brightly; transparent keys show the effective underlying key dimmed with a subtle `▽`.
- **Vial / VIA Configurator Friendly** — use **Pause HID (for Vial/VIA App)** from the menu bar while editing keymaps, then **Reload Keymap from Keyboard** to pull updates immediately. Also supports importing `.vil` / VIA `.json` files.

---

## Install & Run

### Option 1: Nix Flake (`nix-darwin` / Home Manager / `nix run`)
Run directly:
```bash
nix run github:ryanswart/corne-viz
```

Build locally (produces both `result/Applications/CorneViz.app` and `result/bin/corne-viz`):
```bash
nix build
open result/Applications/CorneViz.app
```

Add to your `nix-darwin` or Home Manager flake:
```nix
{
  inputs = {
    corne-viz.url = "github:ryanswart/corne-viz";
  };

  # In your darwinConfigurations / homeConfigurations:
  # environment.systemPackages = [ inputs.corne-viz.packages.${system}.default ];
  # or apply inputs.corne-viz.overlays.default and use pkgs.corne-viz
}
```

### Option 2: Build `.app` Bundle with Swift (macOS 13+)
Requires only Apple Command Line Tools (`xcode-select --install`):
```bash
./build-app.sh
open build/CorneViz.app
```

### Option 3: GitHub Releases
Download `CorneViz-macos-arm64.zip` from the Releases page, unzip, and drag `CorneViz.app` into `/Applications`.

---

## Testing
```bash
swift run CorneVizTests
```

## Notes
- **Opening Vial / VIA configurator:** Click **Pause HID (for Vial/VIA App)** in the `⌨` menu bar menu before editing your layout, then **Resume HID Connection** / **Reload Keymap from Keyboard** when done.
- **Custom QMK Raw HID Push (Optional):** If you compile custom non-VIA QMK firmware that broadcasts `[0xAA, layer]` or `[0xA0, layer]` via `raw_hid_send()`, CorneViz automatically tracks pushed layers too.

## License
MIT — see [LICENSE](LICENSE).
