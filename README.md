# Storyboarder for iPad

A native iPadOS rewrite of the core [Storyboarder](https://github.com/wonderunit/storyboarder) experience:
SwiftUI + Liquid Glass chrome, a custom Metal brush engine, and full read/write compatibility with
desktop `.storyboarder` project folders.

## Layout
- `App/` – SwiftUI app (library, workspace, editor chrome)
- `Packages/StoryboarderCore/`
  - `StoryboardKit` – order-preserving JSON, project model, numbering/timing, file IO, migration
  - `BrushEngine` – Metal layers, brush stamping, compositing, undo
  - `ExportKit` – video, GIF, PDF, FCPXML

## Mac
A native macOS target (`Storyboarder-macOS`) shares every source file with the iPad app. Platform
differences sit behind `#if os(macOS)` and the small shim layer in `App/Sources/Platform/`:
- Windows: a project browser plus one window per project (restored at relaunch, never duplicated).
- Title bar: unified toolbar with the traffic lights; project title, proxy icon and board position
  on the left, Draw / Boards / Shot Generator centred, mode actions and panel toggles on the right.
- Canvas: AppKit `CanvasView` with tablet pressure and tilt, uncoalesced pen events, trackpad
  scroll-to-pan, pinch, rotate and smart zoom, plus View › Zoom In/Out/Actual Size/Zoom to Fit.
- Shot Generator: click to select, drag to look or move, ⌥-drag to orbit, right-drag to truck,
  scroll or pinch to dolly.
- PDF: native Save panel and Print dialog; projects go to the Trash on delete.

## Build
Requires Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```
make build       # generate project + build for the iPad simulator
make run         # build, install and launch on the simulator
make test-core   # package tests on the simulator
make mac         # build the native macOS app (not Catalyst)
make mac-run     # build and open it
cd Packages/StoryboarderCore && swift test --filter StoryboardKitTests   # fast format tests on macOS
```
