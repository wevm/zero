---
'zero-swift': patch
---

A client that another client of the same storage garbage collected while it was away now recovers on its next connect, as upstream Zero now does: the connect fails with `ClientNotFound`, logged as a warning, and `onClientStateNotFound` runs, which by default replaces the client. Before, it connected and asked the server to delete its own state.
