# mdview

A lightweight native macOS markdown viewer. Opens a `.md` file in a WebKit-based window with GitHub-flavored Markdown rendering, syntax highlighting, and live reload.

## Features

- **GFM support** — full GitHub-flavored Markdown via [marked](https://github.com/markedjs/marked)
- **Syntax highlighting** — automatic code block highlighting via [highlight.js](https://github.com/highlightjs/highlight.js)
- **Light and dark mode** — follows the system appearance
- **Live reload** — automatically re-renders when the file is saved
- **Copy buttons** — one-click code block copying
- **Link preview** — shows link URLs on hover

## Requirements

- macOS 12 (Monterey) or later
- Swift 5.9+

## Building

```
swift build -c release
```

The binary is written to `.build/release/mdview`.

## Usage

```
mdview <file.md>
```

You can also reload manually with the toolbar button or **Cmd+R**.

## License

This project is licensed under the MIT License. See the LICENSE file.

Third-party library licenses are listed in THIRD-PARTY-LICENSES.
