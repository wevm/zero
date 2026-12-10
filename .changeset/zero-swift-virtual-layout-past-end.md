---
'zero-swift': patch
---

`VirtualList` no longer stays scrolled past the end of its rows when they get shorter while it lays out: a layout pass that ran out of rounds before it brought the offset back left it there, and the next pass took it for the scroll view's own bounce and kept it until the user scrolled.
