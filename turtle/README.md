# Turtle

Turtle is a personal fork of [Ghostty](https://ghostty.org). It is Ghostty
with a few additions, its own name and icon, and its own application ID so it
can be installed next to Ghostty.

Everything in this directory is specific to the fork. The rest of the
repository is Ghostty with the changes listed below.

## What Turtle adds

### Split layouts

`layout_splits` rearranges every split in the current tab into a preset
layout, like layouts in Kitty.

| Layout       | Arrangement                                             |
| ------------ | ------------------------------------------------------- |
| `tall`       | Focused split on the left, the rest stacked on the right |
| `fat`        | Focused split on top, the rest side by side below        |
| `grid`       | A balanced grid                                         |
| `horizontal` | All side by side                                        |
| `vertical`   | All stacked                                             |

`layout_splits:next` and `layout_splits:previous` cycle through them and skip
any layout that would look the same as the current one.

By default `ctrl+shift+l` (Linux) and `cmd+ctrl+l` (macOS) cycle to the next
layout. To bind specific layouts, add lines like these to the config:

```
keybind = ctrl+alt+1=layout_splits:tall
keybind = ctrl+alt+2=layout_splits:grid
keybind = ctrl+shift+k=layout_splits:previous
```

All of them are also in the command palette under "Split Layout".

### Background tint by program status

A program can tell the terminal what it is doing, and Turtle tints that
split's background to match:

| State     | Meaning             | Default tint |
| --------- | ------------------- | ------------ |
| `working` | Busy                | none         |
| `done`    | Finished            | green        |
| `blocked` | Waiting on you      | amber        |
| `error`   | Failed              | red          |
| `idle`, `clear` | Nothing to report | normal background |

The default tints are blended with your theme's background. Config options:

```
program-status-background = true
program-status-working-background = #1d2a44
program-status-done-background = #14301f
program-status-blocked-background = #3a2c0a
program-status-error-background = #3a1518
```

Programs report a status in one of two ways:

```sh
# Program Status Protocol (OSC 7501)
printf '\e]7501;state=blocked\e\\'

# A notification titled "turtle-status", for programs that can only send
# notification sequences
printf '\e]777;notify;turtle-status;blocked\a'
```

## Claude Code

The `claude/` directory has two helpers. Put the directory on your `PATH`, or
symlink the two scripts into a directory that is.

### Status colors for Claude Code

`claude/hooks.json` is a set of Claude Code hooks that report Claude's state
to Turtle: normal while it works, amber when it needs a permission or an
answer, green when it finishes, red when a turn fails. Merge its `hooks`
object into `~/.claude/settings.json` (or into each account's
`settings.json` if you use `claude-as`). `turtle-status` must be on your
`PATH`.

Claude Code hooks cannot write to the terminal themselves. They return a
sequence for Claude Code to send, and Claude Code only passes on a few kinds,
which is why `turtle-status` uses the notification form. This works in
interactive sessions only, not with `claude -p`.

### Several accounts

`claude-as` runs Claude Code as a named account. Each account is a separate
Claude Code config directory with its own login, settings, and history.

```sh
claude-as work            # first run asks you to log in as that account
claude-as personal
claude-as default         # the normal ~/.claude
```

To continue a conversation under another account, run this in the same
project directory:

```sh
claude-as --handoff work personal
```

It copies the most recent conversation for the directory from `work` to
`personal` and resumes it there. Pass a session ID as a third argument to
pick a specific one.

Cloud sessions belong to the account that started them and can only be
opened by that account. To move one, pull it down first, then hand it off:

```sh
claude-as work --teleport      # pick the cloud session, then exit
claude-as --handoff work personal
```

## Building

Turtle builds exactly like Ghostty. See [HACKING.md](../HACKING.md) for the
toolchain. The short version:

### Linux

Requires Zig 0.17, GTK 4, libadwaita 1.7 or newer, gtk4-layer-shell, and
blueprint-compiler 0.20 or newer.

```sh
zig build -Doptimize=ReleaseFast -p ~/.local
```

This installs `~/.local/bin/turtle` and a desktop entry named Turtle.

### macOS

Requires Zig 0.17 and Xcode.

```sh
zig build -Doptimize=ReleaseFast
```

The app is built at `macos/build/ReleaseLocal/Ghostty.app`. The bundle keeps
Ghostty's file name because the Xcode project and tests refer to it. Copy it
to `/Applications/Turtle.app` to install it. It shows up as Turtle in the
menu bar, Dock, and Spotlight.

## What is not renamed

Turtle keeps Ghostty's internals so that existing setups keep working:

- The config file is still `~/.config/ghostty/config`. Turtle and Ghostty
  share it. Ghostty reports Turtle-only options as unknown but still loads.
- `TERM` is still `xterm-ghostty` and the `GHOSTTY_*` environment variables
  are unchanged, so shell integration and programs that detect Ghostty work.
- Resources install to `share/ghostty`.
- On Linux a small `ghostty` launcher is installed next to `turtle` because
  the shell integration scripts call it by that name. If Ghostty is installed
  in the same prefix, install Turtle to a different prefix.

## Keeping up with Ghostty

```sh
git remote add upstream https://github.com/ghostty-org/ghostty.git
git fetch upstream
git merge upstream/main
python3 turtle/rebrand.py
```

`rebrand.py` replaces Ghostty's application ID with Turtle's in anything
upstream added. It is safe to run repeatedly. To use a different ID, change
`NEW_ID` in that script.

## Logo

The logo sources are `images/turtle/*.svg`. The PNGs under `images/` and
`macos/Assets.xcassets/AppIconImage.imageset` are rendered from them with
`rsvg-convert`.

## License

Turtle is distributed under the same MIT license as Ghostty. See
[LICENSE](../LICENSE). Ghostty is the work of Mitchell Hashimoto and the
Ghostty contributors.
