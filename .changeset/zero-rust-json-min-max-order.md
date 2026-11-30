---
'zero-rust': patch
---

`min_json` and `max_json` over a JSON path that holds both strings and numbers now order strings before numbers, as upstream Zero now does: `min_json` of `"x"` and `2` is `"x"`, not `2`, and `max_json` is `2`. This changes results: before, numbers came first. Synced views show the value zero-cache computes, so this only changes what a mutator's query computes on the client before the server has answered it.
