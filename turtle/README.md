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

### Label in the top right corner

A program can put a short label over the top right corner of its split. It
is drawn over the end of the first row, so whatever the terminal has in
those cells is hidden while the label is up.

```sh
# Show a label. An empty label removes it.
printf '\e]777;notify;turtle-label;staging\a'
printf '\e]777;notify;turtle-label;\a'
```

The label is plain ASCII, at most 64 characters, and never wider than half
the split. Longer labels lose their end.

A label can open a menu when it is clicked. The program sends the items as
`value=title`, separated by `|`:

```sh
printf '\e]777;notify;turtle-label-menu;staging=Staging|prod=Production\a'
```

The menu shows the titles, up to eight of them. Picking one doesn't type
anything into the terminal. Turtle writes the line `label-menu <value>` to
a pipe whose path every program in the split has in `TURTLE_EVENTS`, so
only a program that reads the pipe hears about it, whatever else it is
doing. If nothing is reading, the choice is dropped. A value may only have
letters, digits and `._@+-` in it, and items that break this are left out.

```sh
# Wait for one choice
read -r kind value <"$TURTLE_EVENTS"
```

### Images and video in a terminal

A program in a terminal can ask Turtle to show a file. Turtle draws a small
thumbnail of it in the terminal, at the right end of a line, and it scrolls
with the text. Clicking it opens the file in Quick Look, where the arrow
keys step through everything that split was shown. Video files play there.

```sh
printf '\e]777;notify;turtle-media;thumb=/tmp/chart.thumb.png|full=/tmp/chart.png\a'
```

The request is `key=value` pairs separated by `|`:

| Key      | Value                                                        |
| -------- | ------------------------------------------------------------ |
| `full`   | The file to open, as an absolute path of at most 255 bytes   |
| `thumb`  | A small PNG of it to draw in the terminal                    |
| `anchor` | Text on the line the thumbnail belongs to. May be repeated   |

Without `anchor` the thumbnail goes on the line above the cursor, which for
a command at a shell prompt is the command. With it, the thumbnail goes on
the lowest line on screen that has one of the texts, which lets a program
that draws its own interface say where the picture belongs.

A program on the alternate screen scrolls by redrawing its lines somewhere
else, so there the thumbnail follows its line: Turtle remembers the lines
above it and, after each batch of output, puts the thumbnail back wherever
that text is now, or hides it while the line is off screen. It can lose its
line if the program rewrites the text above it, for example by rewrapping
it after a resize.

A request that is only a path, or one whose thumbnail has no line to go on,
falls back to thumbnails stacked in the top right corner of the split.
`turtle-media;` with nothing after it clears those.

The thumbnails are drawn by the shared core. Opening a file on a click, and
the corner fallback, are in the macOS app only.

### Widgets in a terminal

A widget is an HTML page drawn in the terminal's text, where it scrolls
with everything else. The program makes room for it with a placeholder: a
run of lines, each nothing but `[widget ID K/N]`, with K counting from 1 to
N. Turtle looks for those lines on screen and draws the page over them. The
numbers let it place the page when only part of the placeholder is in view.

```sh
# Say which page the placeholder named "report" stands for: the id is the
# file name without its extension
printf '\e]777;notify;turtle-media;/tmp/report.html\a'

# Print the placeholder, six rows tall
for k in 1 2 3 4 5 6; do echo "[widget report $k/6]"; done
```

The page reloads when the file changes, so a program updates its widget by
writing the file again. A widget is at most 100 columns wide and does not
scroll: the scroll wheel over it moves the terminal's text.

The page is drawn over the terminal's background, with readable default
text. Turtle gives it the terminal's colors as the CSS variables
`--turtle-background` and `--turtle-foreground`. Files next to the HTML file
load by relative path. Links to websites open in your browser.

A page can call `sendPrompt(text)` to type a line into the terminal and
press Enter, which is how a button in a widget answers the program that
showed it. Only the local file that was shown can do this, not a frame
inside it or a website, and control characters are removed so the text
stays one line. Since that line runs as a command if the terminal is at a
shell prompt, an HTML file gets the same trust as the program that asked to
show it.

With `full=/tmp/report.html|panel=1` the page opens in a panel that shares
the split with the terminal instead, with no placeholder needed. The
panel's left edge drags to resize it, and the buttons in its header reload
it, open it in your browser, and close it.

Widgets are in the macOS app only.

### A browser pane

A window has a browser pane on its right side, which stays out of the way
until something is opened in it. Every terminal can have one tab there. You
use the tab like any browser, and a program in the terminal can read and
operate the same tab, so a page you signed in to is one it can work with.

```sh
turtle-browser open github.com/notifications   # show the pane, load a page
turtle-browser text                            # print the page's text
turtle-browser elements                        # list its links, buttons, fields
turtle-browser click "Mark all as read"        # by label, or by number
turtle-browser type 4 "release notes" --enter
turtle-browser screenshot page.png
```

`turtle-browser` with no arguments lists the rest: `find`, `select`, `key`,
`scroll`, `wait`, `eval`, `back`, `forward`, `reload`, `status`, `show`,
`hide` and `close`.

The pane keeps its cookies between runs, apart from your other browsers, so
you sign in to a site there once. The `toggle_browser` keybind action shows
and hides the pane, and gives the focused terminal an empty tab to type an
address into if it has none:

```
keybind = cmd+shift+b=toggle_browser
```

With tabs from more than one terminal of a window, a strip above the
address picks between them. A terminal's commands go to its own tab. One
with no tab reaches the tab the pane is showing instead, and `turtle-browser
--shown <command>` picks that tab from a terminal that has its own. The pane's left edge drags to resize it. A file
a page downloads goes to your Downloads folder.

A program can't type into a field for a password, a one-time code or card
details: `turtle-browser` refuses, and lists such a field without its
content. Those are yours to fill in. A script run with `eval` is not held to
that, so only let programs you trust drive the pane.

How a request gets there: `turtle-browser` writes it as a file next to the
pipe named by `TURTLE_EVENTS`, sends Turtle the file's name in a
notification titled `turtle-browser`, and reads the answer from a file
beside it. Only the name goes through the terminal, so text printed by a
remote host can't make a request.

Passkeys and the system password manager's autofill don't work in the pane.
It is in the macOS app only.

### A dashboard

The same pane has a dashboard, which belongs to no terminal: it is in the
pane of every window, and stays across restarts until you put it away.
For now it shows usage: how much of their allowance your Claude accounts
have spent. On top, every limit pooled over the accounts, then each
account by itself, with the 5-hour session, the week for all models, and
the week for each model that has a limit of its own, such as Fable.

```
keybind = cmd+shift+d=toggle_dashboard
```

By itself the dashboard is a narrow column. With a browser tab open too,
the two share the pane, and a strip at its top picks between them. The
figures are read again every minute while a dashboard is on screen, and
not at all while none is.

They come from `turtle-usage`, which the app runs and which also prints
them in a terminal. It has to be on your `PATH`, or in `~/.local/bin`. See
"Usage of all accounts" below for where it gets them.

The dashboard is in the macOS app only.

## Claude Code

The `claude/` directory has six helpers and the files they need. Put the
directory on your `PATH`, or symlink the scripts into a directory that is.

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

### Which account a split is using

The same hooks label each split running Claude Code with the email address
of the account it is logged in as, using `turtle-label --claude-account`.
The label goes up when a session starts and comes down when it ends, so
after `/login` it shows the old account until the next session.
`turtle-label` must be on your `PATH` too.

Unlike `turtle-status`, `turtle-label` writes to the terminal Claude Code is
running in rather than asking Claude Code to. Claude Code drops what a
`SessionStart` hook asks it to send, because its screen isn't up yet.

`turtle-label some text` sets any label from a shell, `turtle-label --menu
'a=First|b=Second' some text` gives it a menu, and `turtle-label` on its
own removes it.

### Seeing what Claude is looking at

The same hooks show every image a tool call hands to Claude: a file it
reads, a screenshot it takes through an MCP server. A thumbnail appears in
the conversation at the end of the tool call's line, and clicking it shows
you what Claude saw. `turtle-show` must be on your `PATH`, and needs
`python3` and, for making the thumbnails, macOS.

The images you paste into a prompt are shown the same way, at the end of
the line with their `[Image #1]` mark.

Screenshots and pasted images only exist inside the conversation, so the
hooks save them in the temporary directory. They are deleted after a few
days.

`turtle-show <file>...` shows any file from a shell. Claude can run it too,
which is how it shows you a video or a chart it made. The `turtle-show`
skill below tells it so.

### Widgets from Claude

`claude/skills/turtle-show` is a Claude Code skill that teaches Claude to
show you things in Turtle: an image or a video it made, or a widget, which
is a page it writes for a chart, a diagram, a mock-up or a set of choices.
The widget appears inside Claude's reply, over a placeholder block Claude
prints for it. Buttons in a widget can send your choice back to Claude as
your next message. Symlink the directory into `~/.claude/skills/`.

`turtle-show page.html` at a shell prompt prints the placeholder itself,
and `turtle-show --panel page.html` uses the side panel.

### The browser from Claude

`claude/skills/turtle-browser` is a skill that teaches Claude to use the
browser pane: open a site, read it, click and type, and take a picture of
it. When a page asks for a password or a code, Claude asks you to enter it
in the pane and carries on when you say you are done. Symlink the directory
into `~/.claude/skills/`, and `turtle-browser` into a directory on your
`PATH`.

`turtle-browser --hook-start` in the SessionStart hook (see `hooks.json`)
tells each session in Turtle that the pane exists. Without it, a Claude
that also has Claude in Chrome takes "the browser" to mean Chrome and
looks there first.

### A key that opens Claude Code

`next_surface_input` is a keybind action that leaves text for the next
split, tab or window to type once its shell is up. Chained with the action
that opens one, it gives a key that opens Claude Code: here in a new split
with the tab laid out again as a grid, and in a new tab.

```
keybind = cmd+backslash=next_surface_input:claude-as default\n
keybind = chain=new_split:auto
keybind = chain=layout_splits:grid
keybind = chain=goto_split:next
keybind = cmd+shift+backslash=next_surface_input:claude-as default\n
keybind = chain=new_tab
```

The text uses the same escapes as the `text` action. It is dropped if
nothing opens within a couple of seconds. This is in the macOS app only.

### Several accounts

`claude-as` runs Claude Code as a named account. Each account has its own
login. Everything else is shared with the normal `~/.claude`: settings,
hooks, plugins, commands and conversations. So every account behaves the
same and can open every conversation.

```sh
claude-as --add work      # set up an account and log in to it
claude-as --list          # the accounts and who each is logged in as
claude-as work            # run Claude Code as that account
claude-as default         # the normal ~/.claude
```

Accounts live in `~/.claude-accounts`, or `$CLAUDE_ACCOUNTS_DIR`. A new
account starts with a copy of the default account's preferences and MCP
servers, taken once when it is added.

### Making `claude` mean `claude-as` in Turtle

So that you don't have to remember to type `claude-as default`, put this
in your `~/.zshrc`. Turtle sets `TURTLE_EVENTS` in every terminal it opens,
so the function only exists there. A `claude` that Claude Code runs itself
stays the plain command, and so does `command claude`.

```sh
if [[ -n "$TURTLE_EVENTS" ]]; then
  claude() {
    if [[ -n "$CLAUDECODE" ]]; then
      command claude "$@"
    else
      claude-as default "$@"
    fi
  }
fi
```

### Switching account in the middle of a conversation

In a session started with `claude-as`, `/switch` moves the conversation to
the next logged in account and `/switch work` to a particular one. Claude
Code exits and starts again as the other account with the conversation
resumed, which takes a few seconds. The corner label shows the new address.

In Turtle the corner label is also a menu of the other accounts. Click it
and pick one to switch. This works in the middle of a turn too, which it
ends.

It needs three things from this directory:

- `commands/switch.md` in `~/.claude/commands`, which makes `/switch` a
  command.
- The `UserPromptExpansion` hook from `hooks.json`, which does the work. It
  stops `/switch` before it reaches the model, so a switch costs nothing and
  still works when an account is out of usage.
- The `claude-as --session-hook` hook from `hooks.json`, for the menu. It
  notes which conversation the session is in, so that it can be switched
  from outside.
- Optionally `keybindings.json` in `~/.claude`, which binds alt+a to
  `/switch`. To put that on a Turtle key, add this to the config:

  ```
  keybind = cmd+shift+a=esc:a
  ```

What a switch does not carry over:

- Anything still running. Wait for the turn to finish, or interrupt it.
- The arguments the session was started with, such as `--model`.
- The prompt cache, which belongs to the account. The first turn afterwards
  reads the whole conversation again at full price.
- Cloud sessions. They belong to the account that started them and can only
  be opened by that account. See below for how to move one.

A session started with plain `claude` cannot restart itself. `/switch` there
prints the command to run instead. From outside a session,
`claude-as --handoff work personal` resumes the latest conversation for the
current directory under another account.

### Switching by itself when an account runs out of usage

When a turn stops because the account hit a usage limit, a session started
with `claude-as` restarts as the next logged in account, resumes the
conversation and is told to carry on with the task. Only the account
changes, never the model: running out of one model's allowance moves you
to the same model on another account. A session that was on a model other
than the one in your settings, picked for that session or given with
`--model`, is restarted with that model named.

An account that ran out is passed over for an hour when picking where to
go (`CLAUDE_AS_LIMIT_BACKOFF`, in seconds), so two accounts that are both
out don't hand the session back and forth: the second one finds nowhere to
go and the session stays as Claude Code left it, waiting for the limit to
reset. `CLAUDE_AS_AUTO_SWITCH=0` turns the whole thing off.

It is the `StopFailure` hook from `hooks.json`, `claude-as --limit-hook`.
Claude Code runs it for turns that a rate limit ended, and it acts only on
messages that say a plan's limit was hit ("You've hit your ... limit"), not
on a request that was turned away for a moment. Since the hook works
unseen, it notes what it saw and did in `limit-hook.log` in the accounts
directory.

### Usage of all accounts

`turtle-usage` prints how much of its usage allowance each account has
spent, and above that the same limits pooled over all of them:

```
All 2 accounts
  Session     ░░░░░░░░░░░░░░░░░░░░   0.0%
  All models  ██████░░░░░░░░░░░░░░  28.1%  resets in 10h 00m
  Fable       ████████░░░░░░░░░░░░  39.9%  resets Sun 3:59 PM
```

A pooled figure is the share of the accounts' combined allowance that is
spent. An account counts by the size of its plan, so 80% of a Max 20x plan
and 0% of a Max 5x plan pool to 64%. `turtle-usage --json` gives the same
as JSON, which is what the dashboard in Turtle reads.

The figures are the ones Claude Code's `/usage` screen shows. They come
from the same place, which is not a documented interface and may change:
`https://api.anthropic.com/api/oauth/usage`, asked once per account with
the login Claude Code keeps for that account, in the Keychain on macOS.
The login is read and sent there and nowhere else. It is never renewed by
`turtle-usage`, since that would sign Claude Code out of the account. A
login lasts some hours, and Claude Code renews it whenever the account is
used. For an account whose login has run out, the last figures read are
shown with their age, and a limit whose window has ended since then counts
as unspent.

### Moving a cloud session to another account

A cloud session lives with the account that started it. Another account
gets "Session not found" for it, and a share link only lets it read. So it
is brought down to this computer first, as its owner, and carried on from
there:

```sh
# Continue a cloud session in this terminal as the account `work`
claude-as work --from-cloud session_01AbC...
claude-as work --from-cloud https://claude.ai/code/session_01AbC...

# Say whose session it is, instead of having each account tried
claude-as work --from-cloud session_01AbC... --owner default

# Carry it on in a new cloud session of `work` instead of here
claude-as work --from-cloud session_01AbC... --to-cloud

# Start a cloud session from a conversation on this computer
claude-as work --to-cloud [session-id]
```

`--from-cloud` runs `claude --teleport` as the owner, so the same rules
apply: in a repository, run it from a clean checkout of the session's
repository with its branch pushed, and the branch is checked out. Fetching
sends nothing to the model, so it works when the owner is out of usage. The
whole history comes along, and the conversation is then an ordinary one
that `/switch` can move again.

Going up is different. Claude Code can pull a cloud session down but can't
push a conversation's history up, so `--to-cloud` has the account write a
brief of the conversation (one turn of its usage) and starts the cloud
session from that. The cloud session knows what the brief says and no
more. It gets its code from the repository's remote, so push what it needs.

### Choosing how a session starts

`claude-new` shows a form before a session starts, for what the Claude
desktop app asks in its new session bar:

| Row | What it sets |
|---|---|
| Folder | Where the session works. The list is the folders Claude Code has been used in, most recent first. Type to search it, or type a path. |
| Account | Which `claude-as` account runs it. |
| Runs on | This computer; this computer with Remote Control, where the session is in the terminal and claude.ai and the phone app can open it too; or a cloud session, which then asks for a task and shows its thread in the terminal. |
| Conversation | A new one, or the most recent one in the folder. |
| Computer use | Whether Claude may see the screen and work in the apps on it. Claude Code keeps this per folder and account. The form shows what it has now and, if you change it, sends `/mcp enable computer-use` or `/mcp disable computer-use` as the session's first input. |
| Chrome | Whether the session gets the Claude in Chrome tools. |

Arrows move and change, Enter starts the session with `claude-as`, Esc
leaves. To have it on a key that opens a split:

```
keybind = cmd+alt+backslash=next_surface_input:claude-new\n
keybind = chain=new_split:auto
keybind = chain=layout_splits:grid
keybind = chain=goto_split:next
```

Computer use in Claude Code is macOS only and needs a Pro, Max or Ultra
plan. Only one session can control the screen at a time.

A cloud session runs on claude.ai, not on this computer. `claude --cloud`
makes one, prints its address and exits. Claude Code can show a cloud
session in the terminal, but Anthropic turns that on per account, and
where it is off Claude Code says "Attaching to an existing cloud session
is not enabled for your account". So `claude-as <account> --cloud <task>`,
which is what the form runs, makes the session and then shows it with
`claude-cloud`.

### A cloud session in the terminal

```sh
# Open a cloud session that already exists
claude-as work --cloud session_01AbC...
claude-as work --cloud https://claude.ai/code/session_01AbC...

# The viewer by itself
claude-cloud work session_01AbC...
```

`claude-as <account> --cloud <session>` tries Claude Code's own view first
and falls back to `claude-cloud` when the account doesn't have it.

`claude-cloud` prints the session's thread and keeps it up to date: your
messages, Claude's replies, each tool call with the first lines of its
result. Type a message and press Enter to send it. Enter on an empty line
refreshes, Ctrl+J adds a line break, and Ctrl+C twice leaves. The session
keeps running in the cloud after you leave.

| Command | What it does |
|---|---|
| `/open` | Shows the session's page, in the browser pane in Turtle and in your browser elsewhere. |
| `/pull` | Brings the session down to this computer as a normal Claude Code session, as `--from-cloud` does. |
| `/quit` | Leaves. |

It is a reader, not Claude Code's own screen. It gets the thread by
fetching the session's transcript, which takes about five seconds, so what
you see is a few seconds behind. It fetches again and again while the
session works, and every minute or two while it is idle. Fetching and
sending use no model turns of their own. It can't answer a question the
session asks with buttons, approve a plan or stop a running turn: use
`/open` for those.

A session that works on a GitHub repository can only be read from a
checkout of that repository, so start `claude-cloud` there. It reads
through a small copy of the checkout that it makes in the temporary folder
and removes when it leaves. Your checkout and its branch are not touched.

Set `CLAUDE_AS_CLOUD_OPEN=page` to have `--cloud` open the session's page
instead of the viewer, `browser` to always use your browser for that, and
`none` to do neither. The browser pane keeps its own sign-in to claude.ai
and shows a session only while signed in as the account that started it.
For a session that is a real Claude Code screen here and is on claude.ai
too, choose Remote Control, which needs this computer to stay on.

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
Ghostty's file name because the Xcode project and tests refer to it. It
shows up as Turtle in the menu bar, Dock, and Spotlight.

```sh
turtle/install-macos            # install into /Applications
turtle/install-macos --restart  # quit a running Turtle first, start it after
```

Install it with the script, not by copying. A local build is signed in a
way that makes every build look like a new app to macOS, which then asks
again for access to Documents, Downloads and everything else you already
allowed. The script signs the installed copy so that the permissions carry
over from one build to the next. Its header says what that trades away.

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
