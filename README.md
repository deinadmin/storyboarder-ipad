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

## Build
Requires Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```
make build       # generate project + build for the iPad simulator
make run         # build, install and launch on the simulator
make test-core   # package tests on the simulator
cd Packages/StoryboarderCore && swift test --filter StoryboardKitTests   # fast format tests on macOS
```
