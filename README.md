# SimpPaint

SimpPaint is a small, native image editor for macOS. It’s designed for quick edits, simple drawing, and working with individual pixels.

<img width="480" height="428" alt="SimpPaint" src="https://github.com/user-attachments/assets/c103b41b-bb13-4bb8-8730-058c5547399a" />

## Features

- Open images in formats supported by macOS. Save as PNG, JPEG, or HEIC, with a file size estimate and adjustable quality for JPEG and HEIC.
- Create a blank canvas or start from the clipboard. Drop an image from Finder to open it or paste it into your current image.
- Combine rectangular selections, move selected pixels, and undo or redo both edits and selection changes.
- Crop, rotate, flip, and resize images. Change the canvas size without scaling the image.
- Apply Blur, Grayscale, or Pixelate to a selection or the whole image. Preview Blur and Pixelate as you adjust them.
- Zoom in for a pixel grid that fades into view. At 100% zoom, one image pixel corresponds to one physical display pixel.
- Work with transparency and embedded color profiles. Click the bit depth or color space in the bottom toolbar to switch between RGB and RGBA or convert to sRGB, Display P3, or Adobe RGB.

## Limitations

- Drawing has hard edges (no antialiasing). The brush is solid, round, and fully opaque.
- Editing is limited to 8 bits per channel. Higher bit depths and HDR aren’t preserved.
- Only the first frame of an animation or the first image in a multi-image file is opened. Saving also discards most metadata, including camera and location information. Use **Save As** to keep the original.

SimpPaint is intentionally a single-canvas editor. Layers and non-destructive editing are outside its scope.

## Requirements and installation

- macOS 15+ with Apple silicon. Intel Macs are not supported by the prebuilt app.

Open the downloaded DMG, drag **SimpPaint** to **Applications**, and launch it. The app is signed and notarized, so it opens normally without Gatekeeper workarounds. 

## Controls

### Tools

| Tool | Key | How to use it |
| --- | --- | --- |
| Rectangle Select | S | Drag to select. Hold ⇧ to add or ⌥ to subtract. Drag inside to move the outline, or drag an edge or corner of a rectangle to resize it. |
| Move Selected Pixels | M | Drag inside the selection to move its contents. |
| Brush | B | Drag to paint with the primary color. Right-drag for the secondary color. |
| Eraser | E | Erase to transparency on a 32bpp canvas or to the secondary color on a 24bpp canvas. |
| Color Picker | I | Click to sample the primary color or right-click for the secondary color. Increase Size to average a circular area. |
| Flood Fill | F | Click to fill a connected area with the primary color or right-click for the secondary color. Increase Tolerance to include more shades. On a 32bpp canvas, hold ⌥ and click either button to erase to transparency. |
| Line | L | Drag to draw a line. Right-drag for the secondary color. Hold ⇧ to snap to 45° increments. |
| Rectangle | R | Drag to draw an outline, a solid rectangle, or an outline filled with the secondary color. Right-drag to swap colors. Hold ⇧ for a square. |
| Oval | O | Draw an ellipse using the same style and size settings as Rectangle. Right-drag to swap colors. Hold ⇧ for a circle. |

Click the overlapping circles below the tools to choose the primary (upper left) and secondary (lower right) colors.

### Keyboard

| Action | Shortcut |
| --- | --- |
| New image / new from clipboard | ⌘N / ⌥⌘N |
| Open image | ⌘O |
| Save / Save As | ⌘S / ⇧⌘S |
| New window | ⇧⌘N |
| Close window / close all windows | ⌘W / ⌥⌘W |
| Undo / redo | ⌘Z / ⇧⌘Z |
| Cut / copy / paste | ⌘X / ⌘C / ⌘V |
| Select all / deselect | ⌘A / ⌘D |
| Invert selection | ⌘I |
| Erase selection | Delete (⌫) |
| Cancel a drag or drawing in progress, otherwise deselect | Esc |
| Nudge the selection outline (S) or selected pixels (M) | Arrow keys for 1 pixel, ⇧ + arrow keys for 10 |
| Decrease / increase tool size | `[` / `]` |
| Swap colors | X |
| Crop to selection | ⌘K |
| Resize image / change canvas size | ⌥⌘I / ⌥⌘C |
| Zoom to Fit | ⌘0 |
| Zoom to 100% / 200% | ⌘1 / ⌘2 |
| Zoom in / out | ⌘+ / ⌘− |

### Mouse and trackpad

| Input | Action |
| --- | --- |
| Scroll over the canvas | Pan |
| Space + left drag or middle-button drag | Pan |
| Pinch or ⌘ + scroll | Zoom around the pointer |
| Middle click | Zoom to Fit |
| Scroll over the tool’s size or tolerance controls | Adjust the value |

## AI disclosure

Most of the code in this project was written by an AI agent under human direction.
