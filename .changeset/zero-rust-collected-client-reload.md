---
'zero-rust': patch
---

A client that another client of the same storage garbage collected while it was away now recovers on its next connect, as upstream Zero now does: the connect fails with `ClientNotFound`, logged as a warning, and `on_client_state_not_found` runs, which by default replaces the client. Before, it connected and asked the server to delete its own state.
