---
'zero-swift': patch
---

A query's conditions now keep the order they were written in, as upstream Zero now does: the client no longer sorts them, and it runs those without a subquery first. A query whose conditions the client used to reorder gets a new hash, so zero-cache treats it as a new query after the upgrade, and two queries that differ only in the order of their conditions are now two queries.
