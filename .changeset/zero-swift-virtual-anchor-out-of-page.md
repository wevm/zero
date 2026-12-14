---
'zero-swift': patch
---

`VirtualList` no longer moves the rows on screen when rows added above them push them out of the loaded page: the row it held still was among the rows pushed out, so it lost track of how far the rows added above moved them.
