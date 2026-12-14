---
'zero-swift': patch
---

`VirtualList` no longer keeps scrolling back and forth after a jump that landed short of its row at the end of the rows loaded so far. It lined the row up again from rows the next layout moved, as space above them took up a move, and picked the row it holds still from there, so the space went back and forth with the scroll.
