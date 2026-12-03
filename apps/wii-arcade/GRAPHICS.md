# Wii and Wii U Arcade graphics settings

## Game patches

For Wii or GameCube, upload a Dolphin GameINI with Gecko codes as a **Runtime**. Leave the name
and version fields blank and name the file after the full six-character disc ID, for example
`RMCE01.ini` or `RMCE01-60FPS.ini`. The server matches it to the exact disc ID. Use a file for
your disc revision; a match by disc ID alone does not check revision. Open **Dolphin patches**
on the game in the Asset Library and select the patch or **Off**. The server only imports Gecko
code definitions and enabled names, not other emulator settings. If `[Gecko_Enabled]` is absent,
all codes in the file are selected. Use a file that contains only the codes you want.

For Wii U, see [Cemu community graphic packs](../wiiu-arcade/RUNTIME.md#optional-community-graphic-packs).

## Upscaling and frame generation

In the Asset Library, open **Upscaling and frame generation** on the game. You can select
Sharp Bilinear (Dolphin) or Bicubic (Cemu) as the emulator's output filter. These spatial filters
only affect the picture where the emulator scales it up. They do not change render resolution
or generate frames. They are not FSR 4.

For optional frame generation on Windows, upload a ZIP of your licensed Lossless Scaling copy,
with `LosslessScaling.exe` at the root and its companion files beside it. Set **Runtime** to
`lossless-scaling` and **Version** to the installed version. The controller does not install Steam
or bypass any license check. Configure the Lossless Scaling profile on the kiosk once for
`Dolphin.exe` or `Cemu.exe`, enable Auto Scale, and choose a scaling algorithm and/or LSFG there.
Select the uploaded runtime on the game and save. Yui launches the helper with the emulator and
closes the process it started when the emulator exits. Select **Off** to return to the normal
launch. Do not leave a separate instance of Lossless Scaling running when testing this integration.

To set up the profile, select **Open the Lossless Scaling window for setup** in the game's graphics
settings. Save and start the game, then use Alt+Tab on the kiosk to switch to Lossless Scaling.
Add the emulator profile. Clear the setup option for later launches. The arcade reports whether the
helper started or closed; a running process does not mean the profile captured the game.

Select **Show emulator FPS while playing**, even for a baseline with Lossless Scaling off. Test a
repeatable scene after shader compilation settles, with the phone GamePad active for Wii U. On UHD
620-class graphics, only try LSFG 2× if the base frame rate is stable with GPU headroom. Enable
**Draw FPS** in Lossless Scaling for the second run. Compare the emulator's base FPS with Lossless
Scaling's output FPS and check stutter and input lag. If base FPS falls or input feels worse, turn
LSFG off. Lossless Scaling targets the kiosk display, not the phone GamePad stream.
