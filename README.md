# Grabwell Sound & Display

**Every speaker, every app and every screen of your Mac, from one place in the menu bar.**

macOS plays to one speaker at a time, gives every app the same volume, and switches your output whenever a headset
or a video call feels like it. Grabwell Sound & Display fixes that. Play to several speakers together, give each app
its own volume, keep the devices you chose, and set the brightness of all your screens at once.

Free and open source. Part of Grabwell Utilities.

## Features

### Sound

- **Several speakers at once.** Group outputs so they play together: built-in speakers, wired, Bluetooth and AirPlay.
  Each output keeps its own level and balance. Wireless speakers play late, so the app delays the others to line
  them up.
- **A volume for every app.** Turn one app down, boost a quiet one above 100%, mute a noisy one, or send an app to
  its own speaker.
- **Device Guard.** When a headset connects or a call app switches your output or microphone, your choice comes back.
  Output and microphone priority lists decide what's used when devices come and go.
- **Better Bluetooth headphones.** While a headset's microphone is in use, macOS drops its sound to mono call
  quality. The app keeps the microphone on a built-in or wired one instead.
- **Surround and stereo pairs.** Give speakers roles in a 2.0, 4.0 or 5.1 layout, test each side, and swap channels.
- **Effects.** An equalizer, built-in corrections for over 6,000 headphones (from the open OPRA catalogue), your own
  Equalizer APO / AutoEq files, balance, and Audio Units with their presets.
- **Input Mix.** One microphone input that carries your voice and your apps' sound, for calls and recordings.

### Displays

- **One brightness for all screens,** or one screen at a time, with Extra Dim below the lowest hardware level, and above 100% on displays that
  allow it.
- **Resolution, refresh rate and sharp HiDPI modes,** with 15 seconds to keep or undo a change.
- **Main display, display off and on, monitor speakers** (volume of a monitor's own speakers), and **virtual
  displays** for screen sharing and testing.

### Control

- **Presets:** save a sound and display setup, and switch with one click or a shortcut.
- **Displays come back as you left them** after a disconnect or a failed change.
- **Now Playing** with play, pause and skip, and a **sleep timer**.
- **Keys and shortcuts:** the volume and brightness keys with an on-screen display and finer steps, plus your own
  global shortcuts.
- **MIDI controllers:** turn a knob to set a volume, with Learn, ready templates and smooth pickup.
- **Search in Settings,** notifications, and listening statistics with menu bar icons to unlock.
- **Scripts and AI agents:** the `gsd` command, `grabwell-sd://` links for Shortcuts, and an MCP server so an agent
  can check and set your sound and screens.

## Get started

1. **Install.** Download the dmg from [Releases](https://github.com/grabwell-apps/sound-display/releases) and drag Grabwell Sound & Display to Applications. It isn't signed
   with an Apple Developer ID, so the first time macOS refuses to open it. Open it once, then go to System Settings ›
   Privacy & Security and click **Open Anyway**.
2. **Open it** from the menu bar. The panel lists your outputs, your apps and your displays. Click an output to add
   it to the group; drag a slider to set its level.
3. **Allow what you use.** macOS asks the first time a feature needs a permission:
   - **System Audio Recording** for per-app volume, several speakers, effects, lining up and Input Mix. Sound is
     processed in memory only; nothing is recorded or sent anywhere.
   - **Accessibility** for the volume and brightness keys. Shortcuts you set yourself don't need it.
   - **Automation** to show and control what Music and Spotify are playing.
4. **Make it yours** in Settings: favourites and card order, the menu bar icon, the on-screen display, Device Guard's
   priorities, shortcuts and controllers.

From Terminal, `gsd status` shows what's playing where, and `gsd help` lists every command.

## Privacy

Everything happens on your Mac. Sound is processed in memory and never recorded or uploaded, and the app collects
nothing about you.

## Requirements

A Mac with Apple silicon and macOS 14.4 or later. The app can check for new versions itself (Settings › Updates).

## Build from source

```sh
scripts/build-app.sh            # build/Grabwell Sound & Display.app
swift test                      # the tests use pretend sound and display systems: nothing on your Mac is touched
```

## Licence

MIT: see [LICENSE](LICENSE). Display control adapts code from [Crisp](https://github.com/didriksg/crisp) and
[FreeDisplay](https://github.com/huberdf/FreeDisplay), both MIT; their notices are in the app (Settings › About).
Headphone corrections come from [OPRA](https://github.com/opra-project/OPRA) (CC BY-SA 4.0); each preset is credited to
its creator in the app. Changes are listed in [CHANGELOG.md](CHANGELOG.md).
