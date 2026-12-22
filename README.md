# ScreenInScreen

A tiny macOS utility that mirrors an external monitor in a resizable window.

-----------------------------------------------------------------------

## Quick-Start
1. **Download** the latest `ScreenInScreen-<version>.dmg` from the
   [Releases](../../releases/latest) page, open it, and drag **ScreenInScreen**
   to **Applications**.  
2. First launch: the app is ad-hoc signed, not notarized, so macOS blocks it
   once. Open it, dismiss the warning, then click **Open Anyway** under
   System Settings ▸ Privacy & Security. (On macOS 13 and 14, **Right-click**
   → **Open** → **Open** works too.)  
3. Click **OK** when macOS asks for *Screen & System Audio Recording* access
   (or enable ScreenInScreen under System Settings ▸ Privacy & Security ▸
   Screen & System Audio Recording).  
4. The display icon appears in the menu bar—ready to use!

-----------------------------------------------------------------------

## How to Use
| Action                  | How                                                         |
|-------------------------|-------------------------------------------------------------|
| Show / hide preview     | Click menu bar icon → **Show External Screen Preview** **or** press **⌥ B** |
| Switch mirrored display | Click menu bar icon → choose monitor             |
| Control the monitor     | **Click / drag / scroll inside the preview** — it lands on the mirrored monitor |
| Toggle click-through    | Click menu bar icon → **Click Through to Monitor** |
| Presenter mode          | Click menu bar icon → **Presenter Mode (Mac → Monitor)** |
| Hide windows from audience | Click menu bar icon → **Settings…** |
| Pin hidden windows on top (click-through) | Your recorded shortcut, **or** menu bar icon → **Pin Windows** |
| Bring a hidden window to the front | Your recorded shortcut, **or** menu bar icon → **Bring Hidden Window to Front** |
| Freeze the audience's screen | Your recorded shortcut, **or** menu bar icon → **Freeze Audience Screen** |
| Quit ScreenInScreen     | Click menu bar icon → **Quit ScreenInScreen**    |

*Window size & position are remembered across launches.*

### Click-through
With **Click Through to Monitor** enabled (default), the preview acts as a live
touch-pad for the mirrored display: left/right/middle clicks, double-clicks,
drags and scrolling inside the picture are forwarded to the matching spot on
the real monitor, with all modifier keys intact. After a drag the cursor snaps
back over the preview. Use the title bar to move or resize the window itself.
Requires **Accessibility** access (System Settings ▸ Privacy & Security ▸
Accessibility) — the app prompts on first launch and the menu offers a
shortcut until access is granted.

### Presenter mode (reverse mirroring)
The opposite direction: your **Mac's screen is mirrored onto the external
monitor**, but you choose windows the audience must never see. Set the
external display to *extended* (not mirrored) in System Settings ▸ Displays,
then enable **Presenter Mode**. A fullscreen mirror of your Mac screen appears
on the external display, and a floating **Hidden Windows** checklist opens:
tick a window and it vanishes from the audience's view instantly (it stays
visible to you). New windows appear in the mirror automatically; the checklist
refreshes itself. ScreenInScreen's own windows are never shown to the
audience. Turn the mode off via the same menu item, or it ends automatically
when the monitor is unplugged.

**Recording the talk.** To record (or screen-share) exactly what the audience
sees, record the **external display** — e.g. QuickTime ▸ New Screen Recording
▸ pick the external screen. The recording shows the mirror with hidden windows
already removed. Recording the Mac's own screen captures everything,
including the hidden windows.

Ticked windows turn slightly **see-through on your own screen** — right away,
even before presenter mode is on — so you can tell at a glance what the
audience can't see. Set how see-through with the
**See-through on your screen** slider at the top of the Hidden Windows panel
(0 % = off, up to 90 %). Clicks still go to the window as normal.

**Pin on top, click-through.** Record a shortcut under **Pin on top,
click-through** in the Hidden Windows panel (click the button, press the
keys; ⌫ removes it, Esc cancels). Pressing it pins every ticked window: it
stays visible exactly where it was and floats above everything, but clicks and
scrolls go straight through to whatever is behind it — even when that window
becomes active. Press the shortcut again (or use **Pin Windows**
in the menu) to unpin. Under the hood the real window is moved into a screen
corner while a live copy is shown in its place; it is moved back when you
unpin or quit. Needs **Accessibility** access.

**Bring to front.** Record a second shortcut under **Bring to front** in the
same panel. Pressing it makes a ticked window the active one — only that
window, not the app's other windows — so you can jump to your notes without
Mission Control. With several windows ticked, each press moves on to the next
one. Pinned windows are skipped; the window must be on the current Space.
Needs **Accessibility** access.

**Freeze.** Record a third shortcut under **Freeze audience screen** in the
same panel. Pressing it holds the external display on its current picture, so
you can rearrange windows, look something up or prepare the next demo while
the audience keeps seeing the frozen frame. While it's frozen, a small
thumbnail of what the audience sees sits in the bottom-left corner of your
screen with a red **Frozen** badge. Press the shortcut again (or use
**Freeze Audience Screen** in the menu) and the mirror goes live again, and
the thumbnail goes away. Only works while Presenter Mode is on; turning
Presenter Mode off also ends the freeze.

**Screenshots stay private.** Taking a screenshot while presenting (⌘⇧3,
⌘⇧4, ⌘⇧5) doesn't show on the external display: the audience keeps seeing
your screen live, but without the selection box, the dimming, the ⌘⇧5
toolbar or the floating thumbnail — and without the crosshair pointer
(macOS 14 or newer).
ScreenInScreen's own menu and windows never appear on the external display
either.

*The ⌥B shortcut is a system-wide hotkey: it works from any app and needs no
extra permission.*

-----------------------------------------------------------------------

## System Requirements
|                | Minimum                       |
|----------------|-------------------------------|
| **macOS**      | 13.5 (Ventura) or newer       |
| **CPU**        | Intel 64-bit **or** Apple Silicon |
| **Permissions**| Screen & System Audio Recording (asked once); Accessibility for click-through, pinning & bring to front |

*Xcode or developer tools are **not** required to run ScreenInScreen.*

-----------------------------------------------------------------------

## Troubleshooting
* **Black window?**  
  Enable ScreenInScreen under **System Settings ▸ Privacy & Security ▸ Screen & System Audio Recording**.
  ScreenInScreen prompts you and can open that pane directly.  
* **Clicks don't reach the monitor?**  
  Grant **Accessibility** access (see above), and check that
  **Click Through to Monitor** is ticked in the menu bar menu.  
* **Gatekeeper blocked?**  
  Click **Open Anyway** under **System Settings ▸ Privacy & Security** once;
  macOS remembers the choice.

-----------------------------------------------------------------------

## Building from source
Requires Xcode 16 or newer.

```sh
packaging/package.sh   # builds (universal), ad-hoc signs, and creates a DMG
```

The app and DMG land in `build/dd/Build/Products/Release/`. To just build,
open `ScreenInScreen.xcodeproj` in Xcode and run the **ScreenInScreen** scheme.
