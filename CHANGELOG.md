# Changes

## 0.2.1 (23 December 2026)

- **On-screen level:** it now stays 1.5 s after the last change and fades out quickly; with Reduce Motion on it
  disappears without fading. It also shows over full-screen apps by default (to change this, use Settings ›
  Control › "Hide the HUD over full-screen apps").

## 0.2.0 (23 December 2026)

- **Speakers:** 4.0 and 5.1 layouts with a role for each speaker, left/right test and swap, and a physical channel per
  role. Speakers in a group are lined up automatically by their reported delay. Unplugged outputs stay listed and keep
  their place. Choose where alert sounds play and how loud.
- **Safer sound:** if processing stops or can't start, normal playback comes back at once, with Retry.
- **Headphone correction:** a built-in catalogue of 12,594 presets for 6,229 headphones from OPRA, searchable by
  brand, model or creator, each credited to its creator.
- **Effects:** keep an output ready for effects (no gap when turning them on), restore an effect's settings from when
  it was added, bypass all plug-ins at once, plug-in presets and a searchable parameter list.
- **Input Mix:** group meters with clip history, a stereo-only mode, and next/previous input device.
- **Presets:** the name shows on screen when you switch, overwrite a preset with the current setup, next/previous preset.
- **Keys:** a way to take over the volume and brightness keys without the Accessibility permission (try it in
  Settings › Shortcuts), and separate switches for volume and brightness keys.
- **Displays:** adjust brightness together or one display at a time; displays get their mode, place and brightness
  back after a disconnect or a failed change, with a notice when something needs attention.
- **App:** search in Settings, notifications, listening statistics with menu bar icons to unlock, apps shown on the
  output they play on, a suggestion when macOS sends sound to AirPlay on its own, a menu bar tidy-up tip, Mark Problem
  Time in Diagnostic Mode, and saved presets that can't be read are kept instead of lost.
- **Fixed:** the AirPlay line-up was cut short at 0.5 s; automatic update checks didn't run; the diagnostic log stayed
  empty.

## 0.1.0 (23 December 2026)

The first version of Grabwell Sound & Display, a free menu bar app for the Mac (macOS 14.4 or later).

- **Sound:** a panel with every output, volume and mute; play to several outputs at once as a group, each with its own
  level, balance and delay to line them up; a Device Guard that keeps macOS from switching to devices you don't want.
- **Per-app sound:** each app's volume (with boost above 100%), mute and output.
- **Effects:** equalizer, correction profiles in Equalizer APO / AutoEq text form, balance and Audio Units.
- **Input Mix:** a microphone-plus-apps input for calls and recordings, with levels, meters and a test tone.
- **Displays:** one brightness slider for all screens, Extra Dim below the hardware minimum, brightness above 100% on
  displays that allow it, resolution, refresh rate and HiDPI with a 15-second "Keep", main display, display off/on,
  monitor speakers over DDC, and virtual displays.
- **Presets** for sound and display setups, Now Playing, a sleep timer.
- **Control:** global shortcuts, `grabwell-sd://` links, the `gsd` command (with `--json`), an MCP server for AI agents,
  and MIDI controllers (Learn, templates, pickup).
- **AirPlay:** a receiver joins the group, lined up with the other outputs.
