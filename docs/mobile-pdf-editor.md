# Phone and desktop PDF editor

Open **More → Settings → PDF toolbar size** or choose **⋮ → Toolbar size** in an open PDF. The choice is saved on this device. All three sizes use the same single permanent row.

| Size | Bar height | Icon | Button |
| --- | ---: | ---: | ---: |
| Small (default) | 24 dp | 12 dp | 24 × 20 dp |
| Medium | 32 dp | 15 dp | 30 × 28 dp |
| Large | 48 dp | 24 dp | 48 × 44 dp |

Small prioritizes reading space. Choose Large for easier targeting. The operating system's status and navigation areas are separate. The phone layout applies to windows below 600 dp wide and to Android and iOS landscape windows with a short side below 600 dp. Linux, macOS and Windows use the same compact toolbar at every window width. The thumbnail sidebar remains available in wide desktop windows. Larger tablets retain the previous layout.

### Desktop at 795 × 617 dp

![Compact desktop editor with the color bar](mobile-pdf/draw-desktop-window.png)

[Wide desktop with thumbnails at 1440 × 900 dp](mobile-pdf/draw-desktop.png)

### The same PDF at 390 × 844 dp

| Small | Medium | Large |
| --- | --- | --- |
| ![24 dp toolbar](mobile-pdf/draw-phone.png) | ![32 dp toolbar](mobile-pdf/draw-medium-phone.png) | ![48 dp toolbar](mobile-pdf/draw-large-phone.png) |

[Read mode](mobile-pdf/read-phone.png) · [Landscape](mobile-pdf/draw-phone-landscape.png) · [Dark theme](mobile-pdf/dark.png)

## Using the editor

- Swipe the tool row horizontally, or drag with a mouse or pen. The overflow button remains visible. Tap the tab icon to switch, close, or open documents and check their save status. The switcher also provides access to global search, creation commands and a running focus timer.
- Select Read or Draw, or choose a drawing tool directly. Hold the pen, highlighter or eraser for its settings. Tap a preset to apply it and hold it to edit. The color and line weight buttons open the corresponding controls. The sliders icon opens all settings for the current tool.
- With the pen or highlighter selected, a strip of ten colors floats directly below the toolbar. Tap a swatch to apply it or hold it for a custom color. The current swatch has a check mark. Turn off **⋮ → Show color bar** or **Settings → Show PDF color bar** to keep the top of the page uncovered. The overlay leaves the PDF viewport unchanged.
- Use the arrows on the floating page counter to change pages. Hold the number to jump directly. Tap it to open the page controls, including overview, bookmarks, contents, zoom, layout and save status. Scroll the controls sideways for additional actions.
- Search, the writing magnifier, selection controls and study controls float above the document. Use the overflow menu for full screen, search, page commands, study, split views and export.

## Implementation and verification

The workspace keeps the existing mounted tab stack and delegates saves and tab closure to its existing controllers. The toolbar observes display and drawing preferences. Tool dialogs use the same properties panel as the wider editor. The pane overlays sit inside the document stack and take precedence over drawing input. No document, ink or sync format changes are required.

The widget tests in `document_tabs_test.dart`, `editor_toolbar_test.dart` and `text_selection_test.dart` cover geometry, toolbar size persistence, tab state, tool dialogs, input methods, page and selection controls. They use simulated pointer events. Real hardware can differ in stylus and accessibility behavior.

To render the actual editor after building the Flutter test assets, run the following from the repository root with the Flutter SDK on PATH.

```sh
NOTER_DESIGN_PDF_ONLY=1 NOTER_DESIGN_DEVICES=phone,phone-small,phone-landscape,phone-large-text,desktop-window,desktop python3 tools/design_preview.py
```

The preview writes PNGs to `build/design-preview`. Set `NOTER_DESIGN_DARK=1` for the dark theme. The preview uses the same window size for Flutter layout and MediaQuery.
