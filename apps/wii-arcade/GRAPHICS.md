# Wii and Wii U Arcade graphics settings

## Game patches

For Wii or GameCube, Yui **auto-discovers** Gecko patches for each disc's six-character game ID
from Dolphin's official `Data/Sys/GameSettings`, the Dolphin Wiki's Enhancements sections
(region-matched), and the WiiRD/GeckoCodes database (`codes.rc24.xyz`, the same source Dolphin's
built-in Download Codes uses). Discovery runs automatically when a game is uploaded and in the
background for existing games; you can also click **Refresh patches** inside **Dolphin patches**
on the Asset Library page.

Enhancements (60 FPS, 30 FPS, widescreen, deflicker, HUD/camera tweaks) appear at the top, while
general Gecko cheat codes are collapsed under **More Gecko codes**. Codes with unedited
placeholders (`XXXX`) or non-Gecko Action Replay blocks are excluded automatically. Yui also
reads the disc revision byte from the disc header and flags revision mismatches when a patch
specifies a revision.

You can still upload a custom Dolphin GameINI as a **Runtime** (named after the six-character
disc ID, e.g. `RMCE01.ini` or `RMCE01-60FPS.ini`) and combine it with discovered patches. The
server only imports Gecko code definitions and enabled names, never arbitrary emulator settings.

For Wii U, see [Cemu community graphic packs](../wiiu-arcade/RUNTIME.md#optional-community-graphic-packs).

## Upscaling and frame generation

In the Asset Library, open **Upscaling and frame generation** on the game. You can select
Sharp Bilinear (Dolphin) or Bicubic (Cemu) as the emulator's output filter. These spatial filters
only affect the picture where the emulator scales it up. They do not change render resolution
or generate frames. They are not FSR 4.

For optional frame generation on Windows, upload a ZIP of your licensed Lossless Scaling copy,
with `LosslessScaling.exe` and `Lossless.dll` (and companion files) at the archive root. Set
**Runtime** to `lossless-scaling` and **Version** to the installed version. The controller does
not install Steam or bypass any license check.

### How Yui manages Lossless Scaling

- **Managed per-game profile:** Before starting a game, Yui closes any pre-existing Lossless
  Scaling instance gracefully (`WM_CLOSE`), writes a temporary `Yui` AutoScale profile into
  `%LOCALAPPDATA%\Lossless Scaling\Settings.xml` targeting the emulator basename (`Dolphin.exe`
  or `Cemu.exe`, so runtime updates and account switches never break the match) with
  `ScalingFitMode = AspectRatio` (preventing vertical stretching on portrait kiosks),
  `ClipCursor = false`, `MinimizeToTray = true`, and the game's chosen LSFG/scaling/capture
  settings. A one-time `Settings.xml.yui-backup` is saved before the first edit.
- **Launch order & focus:** Yui starts Lossless Scaling minimized before the emulator so Auto
  Scale is ready as soon as the render window appears, treats Lossless Scaling as an allowed peer
  window in `Focus.Hold` so Yui does not fight its overlay, and closes Lossless Scaling
  gracefully (`WM_CLOSE`) on emulator exit before removing the temporary `Yui` profile.
- **Manual setup mode:** If you need to open Lossless Scaling's UI on the kiosk, enable
  **Manual setup mode**. Yui pauses `Focus.Hold` during setup so Alt+Tab works without the
  emulator stealing focus back, skips overwriting `Settings.xml`, and closes Lossless Scaling
  gracefully on exit so your changes save cleanly.
- **Portrait Yui borders:** Because Lossless Scaling renders a fullscreen borderless overlay
  covering Chrome on Windows, Yui hosts its top and bottom letterbox bars (title, picked-by,
  hype combo, performance stats toggle, seat chips, reaction balloons, and join QR) inside two
  borderless `WS_EX_TOPMOST | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW` Chrome strip windows placed
  strictly over Lossless Scaling's black letterbox bands above and below the scaled game. With
  **WGC** capture, Lossless Scaling captures only the emulator window so the borders stay live
  above LSFG without being captured or stealing focus. They hide automatically when Yui lifts
  the full kiosk overlay (e.g. phone motion calibration) and close automatically when Lossless
  Scaling or the game exits.

### Benchmarking LSFG

Select **Show emulator FPS while playing** for a baseline with Lossless Scaling off. Test a
repeatable scene after shader compilation settles, with the phone GamePad active for Wii U. On
UHD 620-class graphics, start with **LSFG 3**, **2×**, **Performance mode**, **75% flow scale**,
**WGC** capture, and **Draw Lossless Scaling FPS counter** enabled. Compare the emulator's base
FPS with Lossless Scaling's output FPS and check stutter and input lag. If base FPS falls or
input feels worse, turn LSFG off. Lossless Scaling targets the kiosk display, not the phone
GamePad stream.
