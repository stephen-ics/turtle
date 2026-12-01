#!/bin/sh
# Turtle's executable is named `turtle`. Ghostty's shell integration scripts
# run `$GHOSTTY_BIN_DIR/ghostty`, so this launcher is installed under that
# name next to the real executable.
exec "$(dirname -- "$0")/turtle" "$@"
