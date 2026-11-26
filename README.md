# Capture Boost

**[Download the installer](https://github.com/Macrosuite-dev/capture-boost/releases/latest/download/CaptureBoost-Setup.exe)** — one file, double-click, press INSTALL. No admin rights, no other installs: Lossless Scaling, ffplay and ffmpeg travel inside it.

[Portable copy instead](https://github.com/Macrosuite-dev/capture-boost/releases/latest/download/CaptureBoost-portable.zip) (unzip anywhere, run `Capture Boost.cmd`).

One big PLAY button. It opens the capture card fullscreen, and Lossless Scaling generates
frames on top of it.

```
PS5 ──HDMI──▶ USB3.0 HD Video Capture ──▶ ffplay fullscreen (1920x1080)
                                              │
                                  Lossless Scaling, LSFG 3 ×2
                                              │
                                     120 fps, same screen
```

Everything it needs is in this folder — **nothing to install**:

| Path | What it is |
| --- | --- |
| `Capture Boost.cmd` | double-click this |
| `CaptureBoost.ps1` | the client (Windows PowerShell 5.1, built into Windows) |
| `Lossless Scaling\` | Lossless Scaling 3.2.1, the pre-installed build |
| `ffmpeg\ffplay.exe` | renders the card fullscreen (ffplay 9.1) |
| `ffmpeg\ffmpeg.exe` | measures the game's real frame rate for the tracker |
| `Capture Boost.ico` | the app icon |
| `config.json` | settings, written by the app |
| `scripts\` | portable build, diagnostics, tests |

## What PLAY does

1. Launches the bundled `ffplay` on the capture card: `-f dshow -video_size 1920x1080
   -framerate 60 -i "video=<your card>" -an -fs -noborder`, fullscreen, no chrome, no audio.
2. Waits for that window and focuses it.
3. Starts the bundled Lossless Scaling if it is not already running, and presses
   `Ctrl+Alt+S` so it takes over the picture.
4. Moves LS's fullscreen output onto the same monitor.
5. Minimises this window, so all you see is the game.

**STOP** always ends the same way: the tracker disappears, frame generation is switched off and the
picture closes — and Lossless Scaling closes too if *Setup → Also close Lossless Scaling on STOP* is
ticked. Pressing PLAY while already playing restarts the stream instead of toggling frame generation
off, and PLAY/STOP both work from the menu.

## FPS tracker

While PLAY is running, a small always-on-top panel sits in the top-right corner of the picture's
monitor and compares the game's own frame rate with what Lossless Scaling puts out:

```
GAME (MEASURED)     LSFG OUTPUT
    30 fps              60 fps
Base  -  card 60 fps  -  target 120  -  60 Hz caps it
```

- `GAME` is measured, not assumed. The card always ships 60 frames a second, so a 30 fps game
  arrives as duplicated pairs; PLAY first reads two seconds of the card with
  `ffmpeg -vf "scale=160:-2,mpdecimate=hi=128:lo=32:frac=0.1"`, which counts only the frames that
  really changed. That rate is the game's own â€” on this PC it reads 30 while GTA VI runs, matching
  the `31 / 60` in Lossless Scaling's own counter. The card is exclusive, so the reading has to
  happen before the picture opens: PLAY takes about two seconds longer and the number is a snapshot
  of that moment. Press PLAY again to re-measure (e.g. after switching between 30 and 60 fps modes).
- `LSFG OUTPUT` is what Lossless Scaling is set to output, re-read every second from LS's own
  settings, clamped to the display refresh when Sync is `VSYNC*` (a 60 Hz screen cannot show 120).
  The bottom line flips to *frame generation off* the moment LS stops generating, and says so when
  the display is what limits the number.

It stays above LS's fullscreen output and disappears on STOP. Turn it off in Setup (*Show the fps
tracker in the corner while playing*) or with `"showFpsOverlay": false` in `config.json`.
### Why 120 can show up as 60

Base is vsync-locked, so target 120 on a 60 Hz display tops out at 60 — that is the panel, not the
app, and the tracker says so (`60 Hz caps it`). The test run on this PC showed exactly that: the
tracker read `30 / 60` and LS counted `31 / 60` while the target was 120. Pick **Smooth 120** or
**Ultra 180** and the output number goes to 120 / 180 (the cap line disappears); set Windows to a
higher refresh rate and press `Configure` again and the panel can actually show it.

## Audio

PLAY opens the card's **video and audio** in one DirectShow input, so the console's sound comes out
of the PC speakers with the picture. The app picks the card's own audio line (the device whose name
matches the card) and remembers it; *Setup → Play the card's audio* switches it off (`"playAudio":
false`). No audio device on the card means a silent picture and a line in the log — never a failure.

**The audio bar** opens with `Ctrl+Alt+A` over the picture, or from *Tools → Audio bar*:

```
AUDIO                                    x
100%                    [ MUTE ]
[============o---------------------]
card audio: <device>
```

The slider sets **ffplay's own Windows audio session**, so system volume, headphones and every other
app keep their levels; `MUTE` mutes only the picture. It also works while the picture is closed
(the controls disable and say so), remembers the volume in `config.json` (`audioVolume`), and closes
with `x` or the same hotkey.

`Fn` never reaches Windows as a key of its own — the keyboard firmware eats it — so **Fn+A** only
works if your keyboard turns that combination into a normal key. *Setup → Audio bar hotkey…* takes
whatever Windows does receive and saves it (`audioHotkeyModifiers`, `audioHotkeyKey`); the default
`Ctrl+Alt+A` always works. If another app already owns the combination the log says so and the menu
item still opens the bar.

## Presets

Three presets, picked with the `LS PRESET` box on the main window. Picking one writes it to Lossless
Scaling straight away (and to `config.json`), and PLAY re-applies it whenever it has to start LS, so
the picture always matches the box:

| Preset | LSFG 3 | Sync | What leaves LS | For |
| --- | --- | --- | --- | --- |
| **Base** | ×2, target 120 | VSync 1 | 120 declared, 60 shown on a 60 Hz screen | the safe default: tear-free, lightest GPU load |
| **Smooth 120** | ×2, target 120 | no sync | 120 fps for real | lowest lag, or a 120 Hz screen — at the cost of tearing |
| **Ultra 180** | ×3, target 180 | no sync | 180 fps for real | 144–180 Hz screens, maximum smoothing of a 30 fps feed |
| *Custom* | your numbers | VSync 1 | from Setup | when you type your own console/target fps |

Smooth 120 and Ultra 180 are the two better-than-Base presets. Both drop the vsync wait
(`SyncMode = OFF`, `MaxFrameLatency = 2`), so generated frames are no longer held for the next
refresh: that removes up to a refresh interval of latency and lets the real output rate pass 60.
What you *see* still depends on the panel — a 60 Hz display has 60 refreshes a second, so on this PC
those two presets show tearing rather than more refreshes until Windows is set to a higher refresh
rate (*Settings → System → Display → Advanced display → refresh rate*), then pick the preset again.

The table lives in `config.json`, so a preset can be edited (`targetFps`, `multiplier`, `syncMode` =
`OFF` / `VSYNC1`…`VSYNC4` / `ADAPTIVE`, `maxFrameLatency`, `flowScale`) or carried to another PC with
the folder. `Configure Lossless Scaling` and PLAY both write the selected one; `activePreset`
remembers it.

## Configure Lossless Scaling (once)

The `Configure Lossless Scaling` button writes the selected preset into LS's `Default` profile —
for Base that is:

```
Frame Generation  = LSFG 3, Fixed, x2, Target 120
Capture API       = WGC        Sync = VSYNC1     Draw FPS = on
Max frame latency = 3          Flow scale = 100
Hotkey            = Ctrl+Alt+S (the same sequence PLAY sends)
```

Smooth 120 writes the same block with `Sync = Off`, target 120 and max frame latency 2; Ultra 180
writes `x3 / Target 180` with sync off.

The original file is kept once as `%LOCALAPPDATA%\Lossless Scaling\Settings.xml.captureboost.bak`.
PLAY writes the selected preset itself whenever it has to start LS (so the first PLAY is already
boosted, and a preset picked while LS was open takes effect on the next PLAY). Two FPS numbers
top-left in LS (base / generated) means it is working.

If LS has never been started, run it once, quit it, then press Configure.

## The bundled build and the registry

This pre-installed Lossless Scaling build ships a `_Lossless Scaling - Registry Fix (Run this
first).reg` file; the client applies the same fix itself (`HKCU\Software\Valve\Steam\Apps\993090`,
`Installed=1`) the first time it starts LS from this folder. Nothing else is written outside
this folder except LS's own settings and picture-related UI state.

## Porting it to another PC

1. `powershell -ExecutionPolicy Bypass -File scripts\make-portable.ps1`
2. Copy `dist\CaptureBoost-portable.zip` (~150 MB) to the other PC, unzip anywhere, run
   `Capture Boost.cmd`. First run detects that PC's capture card and writes a fresh config.

Because the players travel with the app, a new machine needs nothing installed: Windows 10/11
and a UVC capture card is enough. Only Windows PowerShell has to be there, which it is on every
Windows 10/11 install.

Machine paths that do not exist are re-detected, and anything inside this folder is stored as a
relative path (`.\ffmpeg\ffplay.exe`), so a copied folder keeps working. A read-only folder
keeps its config in `%LOCALAPPDATA%\CaptureBoost\config.json`.

## Installer (for anyone)

`dist\CaptureBoost-Setup.exe` is one file that puts the whole app on a PC — no admin prompt, no other
installs, nothing to unpack:

1. double-click it, press **INSTALL** (pick whether you want shortcuts and whether to open the app)
2. it installs for the current user into `%LOCALAPPDATA%\Programs\Capture Boost`
3. desktop shortcut, plus Start Menu entries *Capture Boost* and *Uninstall Capture Boost*
4. a *Capture Boost 1.5* entry appears in **Apps & features**, so removal is a normal uninstall

`scripts\make-installer.ps1` builds it: it compiles `installer\Setup.cs` with the .NET Framework
compiler that ships with Windows, then appends the portable zip to the stub
(`[stub][zip][length][CAPBOOSTPAYLOAD1]`), so the single exe carries the app, Lossless Scaling and
ffplay. Scripted use:

```
CaptureBoost-Setup.exe --silent
CaptureBoost-Setup.exe --silent --dir "D:\Apps\Capture Boost" --no-shortcuts
"Uninstall Capture Boost.exe" --uninstall --silent --dir "<install folder>"
```

## Menus

| Menu | Items |
| --- | --- |
| Game | Start playing, Stop, Exit |
| Setup | Setup..., Configure Lossless Scaling, Preset (Base / Smooth 120 / Ultra 180 / Custom), Also close Lossless Scaling on STOP |
| Tools | Audio bar (Ctrl+Alt+A), Diagnose, Open app folder, Open README, Open Lossless Scaling, Restart client |
| Help | About |

Every menu item calls the same function as the matching button, so the two cannot drift apart.

## Setup dialog

| Field | Notes |
| --- | --- |
| Capture device | your card; picked from Windows' camera list |
| `ffplay.exe` | the picture renderer; defaults to the bundled copy |
| `LosslessScaling.exe` | defaults to the bundled copy |
| Console fps / Target fps | sets the LS multiplier (target ÷ console); saving numbers that match no preset switches the box to *Custom* |
| LS preset (main window) | Base / Smooth 120 / Ultra 180 / Custom — written to LS immediately |
| Keep LS output on the same screen | repositions LS's overlay if it lands on another monitor |
| Minimize this window while playing | so the screen shows only the game |
| Show the fps tracker in the corner while playing | real vs. generated fps, top-right |
| Play the card's audio while playing | console sound out of the PC speakers |
| Audio device | the card's audio line; *Refresh* lists them, matched to the card automatically |
| Audio bar hotkey… | press the combination you want (default Ctrl+Alt+A) |

`config.json` mirrors that, plus `activePreset` + `presets` (the three presets above), `playAudio`,
`audioDevice`, `audioVolume`, `audioHotkeyModifiers`/`audioHotkeyKey`, `previewTitle`, `captureWidth`/`captureHeight`/`captureFps`
(1920/1080/60), `hotkeyModifiers`+`hotkeyKey` (`CTRL+ALT+S`), `fullscreenKey` (`F11`, only used
by the capture-app fallback), `startCaptureApp`, `maximizePreview`, `lsWarmupMs`,
`hotkeyDelayMs`, `waitForWindowSeconds`, `showFpsOverlay`, and `sourceFps`/`targetFps` (60 → 120,
the multiplier LS is configured with).

Command line:

```
powershell -NoProfile -STA -ExecutionPolicy Bypass -File CaptureBoost.ps1 -Mode play
powershell -NoProfile -STA -ExecutionPolicy Bypass -File CaptureBoost.ps1 -Mode stop
powershell -NoProfile -STA -ExecutionPolicy Bypass -File CaptureBoost.ps1 -Mode setup
powershell -NoProfile -STA -ExecutionPolicy Bypass -File CaptureBoost.ps1 -Mode configure
powershell -NoProfile -STA -ExecutionPolicy Bypass -File CaptureBoost.ps1 -Mode diagnose
powershell -NoProfile -STA -ExecutionPolicy Bypass -File CaptureBoost.ps1 -Mode selftest
```

## PS5

- **HDCP off**: Settings → System → HDMI → *Enable HDCP* → off, or the picture is black.
- 1080p output. HDR off if the image looks washed out.

## Troubleshooting

| Symptom | Fix |
| --- | --- |
| "No picture window appeared" | card not plugged in — press Diagnose |
| Black picture | HDCP still on, or the PS5 is asleep |
| "frame generation is Off" | press Configure (close LS first) |
| No generated frames, only the feed | LS frame generation is `Off` — press Configure |
| LS overlay on the wrong monitor | tick *keep LS output on the same screen*, or set the display in LS |
| Feels laggy | 30 → 60 through LSFG adds a couple of frames of latency |

## Honest limits

Verified on this PC: PLAY opens the card fullscreen at 1920×1080, STOP closes it and leaves no
ffplay or Lossless Scaling behind, Configure rewrites `Settings.xml` (what each preset writes is in
the table below), the bundled ffplay 9.1 and Lossless Scaling 3.2.1 run, the registry fix writes
`Installed=1`, device and path detection works with the bundled copies, and the UI (17 controls in
`selftest`) builds.

The installer was installed, inspected and removed on this PC: silent install into a temporary folder,
`selftest` from the installed copy, silent uninstall leaving the folder gone; then a real install to
`%LOCALAPPDATA%\Programs\Capture Boost` with the desktop shortcut, the Start Menu folder (*Capture
Boost* + *Uninstall Capture Boost*) and the *Apps & features* entry pointing at the uninstaller.

Audio: ffplay's Windows audio session was found and its volume changed `1.00 → 0.42` and back, mute
worked, `Ctrl+Alt+A` was refused to a second process (so the client owns it) and toggled the bar open
and closed, and *Tools → Audio bar* opened the same 360×154 panel.

Presets, read back from `Settings.xml` after `Configure`:

| Preset | FrameGeneration | LSFG3Mode1 | Multiplier | Target | SyncMode | MaxFrameLatency |
| --- | --- | --- | --- | --- | --- | --- |
| Base | LSFG3 | FIXED | 2 | 120 | VSYNC1 | 3 |
| Smooth 120 | LSFG3 | FIXED | 2 | 120 | OFF | 2 |
| Ultra 180 | LSFG3 | FIXED | 3 | 180 | OFF | 2 |
| Custom | LSFG3 | FIXED | 2 | 120 | VSYNC1 | 3 |

Live runs through this PC's card, pressing PLAY with each preset (the tracker's own numbers):

| Preset | Tracker |
| --- | --- |
| Smooth 120 | `GAME (MEASURED) 31 fps` / `LSFG OUTPUT 120 fps`, bottom line `Smooth 120 - card 60 fps - target 120` |
| Ultra 180 | `GAME (MEASURED) 31 fps` / `LSFG OUTPUT 180 fps`, bottom line `Ultra 180 - card 60 fps - target 180` |

With Base the same panel reports `60 fps` and `target 120 - 60 Hz caps it`, which is the difference
the two extra presets make.

A live run with a PS5 feed through the card: PLAY put the console up, LS took the picture over and
its counter read `31 / 60` (game 31 fps, output 60), and the corner tracker read `60 / 60` with
`target 120 - 60 Hz display caps it` — the two agree. STOP closed the picture and switched frame
generation off.

Not verified: sound from the capture card itself — the card was not enumerated while this was checked
(only `Snap Camera` and `OBS Virtual Camera` were present), so the audio path is written and the
volume/session part is proven, but the console's own sound was not heard in this run; 120 or 180 fps
actually shown on screen, since this PC's panel is 60 Hz; and that LS's overlay is pinned to the right
monitor on a multi-monitor setup. `LSFG OUTPUT` is the rate Lossless Scaling is set to produce, not a
measurement of the frames it manages to deliver, and the generated picture's quality was not compared
frame by frame.
