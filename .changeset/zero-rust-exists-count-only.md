---
'zero-rust': minor
---

While it processes a push, an `EXISTS` condition now counts the subquery rows it already tracks instead of fetching them, as the JS client does (`countOnly`). The changes it pushes now match JS's when a batch briefly leaves the two apart, such as when it removes a row and adds it back.

This changes two public types in `zero_client::ivm`:

- `FetchRequest` has a new field, `count_only: bool`. Code that builds a `FetchRequest` with every field named must add it; `..FetchRequest::default()` keeps working.
- `RelationshipStream` is now `Rc<dyn Fn(bool) -> NodeStream>`. The argument is `count_only`: pass `false` to read the children, and give a relationship you create a closure that takes it, such as `Rc::new(|_| empty())`.
