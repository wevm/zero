---
'zero-swift': patch
---

`like` and `ilike` patterns now match as upstream Zero and the replica do: `_` matches one character even outside the Basic Multilingual Plane, so `"a😀b"` is `like` `"a_b"`, and `ilike` lowercases both sides before it matches, so `"İ"` (which lowercases to two characters) is no longer `ilike` `"_"` and `"ς"` is no longer `ilike` `"%Σ%"`. This changes results only for such characters. Synced views show what zero-cache computes, so this changes what a query computes on the client before the server answers it.
