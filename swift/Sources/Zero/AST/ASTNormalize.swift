/// AST normalization (`normalizeAST` in `packages/zero-protocol/src/ast.ts`):
/// `related` sorted by alias, `where` flattened. Two ASTs that describe the
/// same query, with their conditions listed in the same order, hash the same
/// once normalized.
extension AST {
  package func normalized() -> AST {
    var ast = self
    ast.where = `where`.map { Self.normalizeSubqueries($0) }.map(Self.normalizeCondition)
    if let related {
      let normalized = related.map { r -> CorrelatedSubquery in
        var r = r
        r.subquery = r.subquery.normalized()
        return r
      }
      ast.related = Self.normalizeRelated(normalized)
    }
    return ast
  }

  static func normalizeSubqueries(_ cond: Condition) -> Condition {
    switch cond {
    case .simple:
      return cond
    case .correlatedSubquery(var related, let op, let flip, let scalar):
      related.subquery = related.subquery.normalized()
      return .correlatedSubquery(related: related, op: op, flip: flip, scalar: scalar)
    case .and(let c):
      return .and(c.map(normalizeSubqueries))
    case .or(let c):
      return .or(c.map(normalizeSubqueries))
    }
  }

  static func normalizeRelated(_ related: [CorrelatedSubquery]) -> [CorrelatedSubquery] {
    for i in related.indices.dropFirst() where cmpRelated(related[i - 1], related[i]) > 0 {
      return JSSort.sorted(related, by: cmpRelated)
    }
    return related
  }

  package static func normalizeCondition(_ cond: Condition) -> Condition {
    switch cond {
    case .simple, .correlatedSubquery:
      return cond
    case .and(let children), .or(let children):
      let isAnd: Bool
      if case .and = cond { isAnd = true } else { isAnd = false }
      var conditions: [Condition] = []
      for c in children {
        let n = normalizeCondition(c)
        switch (isAnd, n) {
        case (true, .and(let nested)), (false, .or(let nested)):
          conditions.append(contentsOf: nested)
        default:
          conditions.append(n)
        }
      }
      // A singleton conjunction is the condition itself. Empty ones are
      // meaningful: an empty `and` is true and an empty `or` is false.
      if conditions.count == 1 {
        return conditions[0]
      }
      // Not sorted: the filters test the conditions in this order and stop
      // at the first that decides the result, so the order the query lists
      // them in is the order they run in.
      return isAnd ? .and(conditions) : .or(conditions)
    }
  }

  static func cmpRelated(_ a: CorrelatedSubquery, _ b: CorrelatedSubquery) -> Int {
    StringCompare.utf8(a.subquery.alias ?? "", b.subquery.alias ?? "")
  }
}

extension AST.StaticField {
  var json: JSONValue {
    switch self {
    case .single(let s): .string(s)
    case .path(let p): .array(p.map { .string($0) })
    }
  }
}
