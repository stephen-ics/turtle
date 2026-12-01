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

A widget is one HTML file shown as a live page inside your reply, the way a
chart or a form appears inline in a chat app. Use it for anything the user
would rather look at or click than read: a chart, a diagram, a comparison
table, a mock-up, a form with choices, a small calculator.

1. Write one self-contained `.html` file. Give it a short, distinct name,
   such as `latency-chart.html`: the name is how Turtle tells widgets
   apart. Put it in your scratchpad directory if you have one, otherwise in
   the project's temporary or build output directory. Do not put it where
   it would be committed.
2. Run `turtle-show --rows 14 /absolute/path/to/latency-chart.html`. Pick
   the number of rows to fit the page: a row is about 18 pixels tall, so 14
   rows is about 250 pixels. The most is 80.
3. Put the widget's placeholder in your reply, where the widget should
   appear. The command tells you the lines. They go in a fenced code block
   with nothing else in it:

   ````
   ```
   [widget latency-chart 1/14]
   [widget latency-chart 2/14]
   ...every line up to...
   [widget latency-chart 14/14]
   ```
   ````

   Write every line out, one per line, in order. Turtle draws the page over
   those lines, so the user never sees them. Without them there is no room
   for the widget and it does not appear.
4. Say what the widget shows in a sentence before or after the block.

To change a widget, write the file again. It reloads by itself, so there is
no need to run `turtle-show` or print the placeholder twice. A new file
name is a new widget and needs its own placeholder.

### Writing the page

- The widget is as wide as the conversation, up to about 800 pixels, and
  exactly as tall as the rows you asked for. The width changes with the
  user's window and splits. Lay out for that: no fixed widths, and
  `max-width: 100%` on images, SVG and canvas.
- Everything must fit the height, because the widget does not scroll: the
  scroll wheel moves the conversation. Give a chart an explicit height in
  pixels instead of letting it grow with the width, and ask for more rows
  if the content needs them.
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
