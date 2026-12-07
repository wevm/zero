---
'zero-swift': patch
---

`VirtualList` with `totalRows` no longer moves the rows on screen when, at rest, it takes out the space above them that's over its estimate: the scroll that goes with it paged from where the rows were before the space went, loaded a page without them, and they came back elsewhere.
