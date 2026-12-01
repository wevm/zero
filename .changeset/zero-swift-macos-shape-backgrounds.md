---
'zero-swift': patch
---

`VirtualList`'s docs now warn that on macOS 27 a background or an overlay drawn from a bare `ShapeStyle` in a row, the header or the footer, such as `.background(.quaternary)`, has SwiftUI lay that view and the window's root view out again on every frame the list scrolls. Drawn in a shape, as in `.background(.quaternary, in: Rectangle())`, it looks the same without that work. A debug build's blank-space tint (`-ZeroVirtualTintBlankSpace YES`) now draws each row's backdrop in a shape, so the tint no longer adds that work to every row on each frame.
