---
name: turtle-show
description: Show the user an image, a video, a chart, a diagram or an interactive HTML widget beside the terminal. Use when running in the Turtle terminal (the TURTLE_EVENTS environment variable is set) and a visual would explain something better than text, or the user asks to see, show, preview, visualize, chart, diagram or mock up something.
---

# Showing things in Turtle

Turtle is the terminal the user is running you in. It can show files next to
the conversation. First check that you are in it:

```sh
[ -n "$TURTLE_EVENTS" ] && command -v turtle-show
```

If that prints nothing, this skill does not apply. Answer in text.

## Images and video

```sh
turtle-show /absolute/path/to/file.png
turtle-show clip.mp4 chart.png
```

Each file becomes a small thumbnail in the conversation, at the end of the
line of the shell command that showed it. The user clicks it to see it full
size, and video plays there. The command prints nothing when it works.
Images you read with the Read tool are shown automatically, so only run
this for files you made or found that the user should look at.

## Widgets

A widget is one HTML file shown as a live page in a panel beside the
terminal. Use it for anything the user would rather look at or click than
read: a chart, a diagram, a comparison table, a mock-up, a form with
choices, a small calculator.

1. Write one self-contained `.html` file. Put it in your scratchpad
   directory if you have one, otherwise in the project's temporary or build
   output directory. Do not put it where it would be committed.
2. Run `turtle-show /absolute/path/to/widget.html`.
3. Tell the user in one line what you put there.

To change a widget, write the file again. The panel reloads by itself, so
there is no need to run `turtle-show` twice. `turtle-show --clear` closes it.
There is one widget per split, and a new one replaces the old one.

### Writing the page

- The panel is narrow, often 400 to 600 pixels wide, and the user can resize
  it. Lay out for that: one column, no fixed widths, `max-width: 100%` on
  images, SVG and canvas.
- Do not set a page background. The page is drawn over the terminal's own
  background, and text is already readable by default. Turtle defines
  `--turtle-background` and `--turtle-foreground` and sets `color-scheme` to
  match the terminal, so build other colors from those, for example
  `color-mix(in srgb, var(--turtle-foreground) 15%, transparent)` for a
  border.
- Inline your CSS and JavaScript. Scripts from a CDN load, but the user may
  be offline, so prefer plain SVG or canvas for a simple chart.
- Images and other files next to the HTML file load by relative path.
  Nothing else on disk is readable from the page.
- Links to websites open in the user's browser, not in the panel.

### Letting the user answer by clicking

`sendPrompt(text)` types `text` into the terminal and presses Enter, which
sends it to you as the user's next message. Use it for buttons that continue
the conversation:

```html
<button onclick="sendPrompt('Go with option B, the queue-based design')">
  Choose B
</button>
```

- Call it only from something the user clicked, never when the page loads.
- The text is sent as one line. Write it as the user would say it, and make
  it stand on its own: the user may click it several messages later.
- Don't use it for anything destructive. A click should never be the only
  confirmation for deleting or publishing something.
