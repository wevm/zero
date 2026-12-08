---
'zero-swift': patch
---

While it processes a push, an `EXISTS` condition now counts the subquery rows it already tracks instead of fetching them, as the JS client does (`countOnly`). The changes it pushes now match JS's when a batch briefly leaves the two apart, such as when it removes a row and adds it back.
