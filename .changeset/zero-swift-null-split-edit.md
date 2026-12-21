---
'zero-swift': patch
---

An edit to a row whose relationship key stays `null` now reaches views as one edit, as upstream Zero now does, instead of a remove and an add of the row.
