---
'zero-swift': patch
---

A push that leaves a limited subquery without the bound its edits need now fails with JS's "Bound should be set" error, as the JS client does, instead of stopping the app on a precondition.
