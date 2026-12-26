/// Connects a pipeline being built to its environment
/// (`BuilderDelegate` in `packages/zql/src/builder/builder.ts`).
package protocol BuilderDelegate: AnyObject {
  /// Apply `where` filters even when the source applies them all.
  var applyFiltersAnyway: Bool { get }
  /// Allow NOT EXISTS. Only the server does: a client cannot tell a row
  /// that does not exist from one that is not synced.
  var enableNotExists: Bool { get }
  /// Do not copy a parent's conditions on correlation columns into its
  /// subqueries.
  var disableCorrelatedPredicatePushdown: Bool { get }
  /// The synced client's mode: an aggregate or a grouping is read from the
  /// synthetic source the server streams its rows to, rather than computed
  /// from rows the client doesn't have.
  var aggregatesFromSource: Bool { get }
  func getSource(_ tableName: String) -> (any Source)?
  /// The source of a relationship aggregate's or a grouped query's rows,
  /// which the name doesn't describe, made with this shape if it's new.
  /// `optimistic` lets the client move it when it writes a child row.
  func getAggregateSource(
    _ name: String, columns: [(String, ColumnSchema)], primaryKey: [String],
    optimistic: OptimisticAggregate?
  ) -> (any Source)?
  /// The names a synced aggregate row has `table`'s `columns` under: the
  /// server's, which it computed them with.
  func aggregateKeyColumns(_ table: String, _ columns: [String]) -> [String]
  func decorateInput(_ input: any Input, name: String) -> any Input
  func addEdge(_ source: any InputBase, _ dest: any InputBase)
  func decorateFilterInput(_ input: any FilterInput, name: String) -> any FilterInput
  func decorateSourceInput(_ input: any SourceInput, queryID: String) -> any Input
  func mapAst(_ ast: AST) -> AST
}

extension BuilderDelegate {
  package var applyFiltersAnyway: Bool { false }
  package var enableNotExists: Bool { false }
  package var disableCorrelatedPredicatePushdown: Bool { false }
  package var aggregatesFromSource: Bool { false }
  func getAggregateSource(
    _ name: String, columns: [(String, ColumnSchema)], primaryKey: [String],
    optimistic: OptimisticAggregate?
  ) -> (any Source)? { getSource(name) }
  package func aggregateKeyColumns(_ table: String, _ columns: [String]) -> [String] { columns }
  package func decorateInput(_ input: any Input, name: String) -> any Input { input }
  package func addEdge(_ source: any InputBase, _ dest: any InputBase) {}
  package func decorateFilterInput(_ input: any FilterInput, name: String) -> any FilterInput {
    input
  }
  package func decorateSourceInput(_ input: any SourceInput, queryID: String) -> any Input { input }
  package func mapAst(_ ast: AST) -> AST { ast }
}

/// The limit put on EXISTS subqueries: one row is enough, a few more keep
/// a removal from emptying it.
let existsLimit = 3
let permissionsExistsLimit = 1

/// Builds a pipeline from an AST (`buildPipeline`).
package func buildPipeline(
  _ ast: AST, _ delegate: any BuilderDelegate, queryID: String
)
  throws(PipelineError) -> any Input
{
  var ast = delegate.mapAst(ast)
  if ast.groupBy != nil && ast.aggregate?.distinct != nil {
    throw PipelineError("a count of distinct values per group is not supported yet")
  }
  // A synced client reads a top-level aggregate's or a grouping's rows from
  // their source: the table isn't synced, and ordering doesn't apply.
  if (ast.aggregate != nil || ast.groupBy != nil) && delegate.aggregatesFromSource {
    return try buildPipelineInternal(ast, delegate, queryID, "")
  }
  if ast.groupBy != nil || ast.aggregate?.distinct != nil {
    // A grouping's input is sorted by its columns first, so the rows of a
    // group are adjacent (see GroupBy).
    ast.orderBy = groupOrdering(ast)
  }
  ast = try completeOrdering(ast) { (table) throws(PipelineError) in
    guard let source = delegate.getSource(table) else {
      throw PipelineError("Source not found: \(table)")
    }
    return source.tableSchema.primaryKey
  }
  if !delegate.disableCorrelatedPredicatePushdown {
    ast = pushDownCorrelatedPredicates(ast) { delegate.getSource($0)?.tableSchema.columns ?? [:] }
  }
  return try buildPipelineInternal(ast, delegate, queryID, "")
}

/// Values for static parameters (`StaticQueryParameters`).
package struct StaticQueryParameters {
  package var authData: JSONObject?
  package var preMutationRow: Row?

  package init(authData: JSONObject?, preMutationRow: Row? = nil) {
    self.authData = authData
    self.preMutationRow = preMutationRow
  }
}

/// `bindStaticParameters`: replaces static parameters with their values.
package func bindStaticParameters(_ ast: AST, _ params: StaticQueryParameters?) -> AST {
  func bindValue(_ v: AST.ValuePosition) -> AST.ValuePosition {
    guard case .static(let anchor, let field) = v else { return v }
    guard let params else { preconditionFailure("Static query params do not exist") }
    let anchorValue: JSONObject? =
      anchor == .authData ? params.authData : params.preMutationRow?.object
    guard let anchorValue else { return .literal(.null) }
    switch field {
    case .single(let f):
      return .literal(anchorValue[f] ?? .null)
    case .path(let path):
      var current: JSONValue? = .object(anchorValue)
      for f in path { current = current?.objectValue?[f] }
      return .literal(current ?? .null)
    }
  }
  func bindCondition(_ c: AST.Condition) -> AST.Condition {
    switch c {
    case .simple(let op, let left, let right):
      return .simple(op: op, left: bindValue(left), right: bindValue(right))
    case .correlatedSubquery(var related, let op, let flip, let scalar):
      related.subquery = visit(related.subquery)
      return .correlatedSubquery(related: related, op: op, flip: flip, scalar: scalar)
    case .and(let cs): return .and(cs.map(bindCondition))
    case .or(let cs): return .or(cs.map(bindCondition))
    }
  }
  func visit(_ node: AST) -> AST {
    var n = node
    n.where = node.where.map(bindCondition)
    n.related = node.related?.map { sq in
      var s = sq
      s.subquery = visit(sq.subquery)
      return s
    }
    return n
  }
  return visit(ast)
}

/// Throws if `condition` has a NOT EXISTS outside nested subqueries.
func assertNoNotExists(_ condition: AST.Condition) throws(PipelineError) {
  switch condition {
  case .simple: return
  case .correlatedSubquery(_, let op, _, _):
    if op == .notExists {
      throw PipelineError(
        "not(exists()) is not supported on the client - see https://bugs.rocicorp.dev/issue/3438")
    }
  case .and(let cs), .or(let cs):
    for c in cs { try assertNoNotExists(c) }
  }
}

struct CSQCondition {
  var related: AST.CorrelatedSubquery
  var op: AST.CorrelatedSubqueryOperator
  var flip: Bool?
}

func buildPipelineInternal(
  _ astIn: AST,
  _ delegate: any BuilderDelegate,
  _ queryID: String,
  _ name: String,
  partitionKey: [String]? = nil,
  isNonFlippedExistsChild: Bool = false
) throws(PipelineError) -> any Input {
  if astIn.groupBy != nil && !name.isEmpty {
    throw PipelineError("groupBy is only supported at the top level")
  }
  if astIn.aggregate != nil && astIn.groupBy == nil && delegate.aggregatesFromSource {
    // The one precomputed row, from `aggregate:<queryID>`.
    let table = topLevelAggregateTableName(queryID)
    guard let source = delegate.getSource(table) else {
      throw PipelineError("Aggregate source not found: \(table)")
    }
    let conn = try source.connect(
      sort: [AST.OrderPart(AggregateColumns.key, .asc)], filters: nil, splitEditKeys: nil)
    return delegate.decorateInput(
      delegate.decorateSourceInput(conn, queryID: queryID), name: "\(name):aggregateSource")
  }
  if astIn.groupBy != nil && delegate.aggregatesFromSource {
    return try groupFromSource(astIn, delegate, queryID, name)
  }
  guard let source = delegate.getSource(astIn.table) else {
    throw PipelineError("Source not found: \(astIn.table)")
  }
  let ast = uniquifyCorrelatedSubqueryConditionAliases(astIn)
  if !delegate.enableNotExists, let w = ast.where { try assertNoNotExists(w) }

  let csqConditions = gatherCorrelatedSubqueryQueryConditions(ast.where)
  var splitEditKeys = Set(partitionKey ?? [])
  for csq in csqConditions {
    for key in csq.related.correlation.parentField { splitEditKeys.insert(key) }
  }
  for csq in ast.related ?? [] {
    for key in csq.correlation.parentField { splitEditKeys.insert(key) }
  }
  if isNonFlippedExistsChild {
    // JS asserts these, which throws.
    if ast.start != nil { throw PipelineError("EXISTS subqueries must not have start") }
    if ast.related != nil { throw PipelineError("EXISTS subqueries must not have related") }
  }

  // Cap needs an unordered connection, but a flipped subquery in the where
  // builds a UnionFanIn, which needs order. Fall back to Take then.
  let useCap =
    isNonFlippedExistsChild && !(ast.where.map(conditionIncludesFlippedSubqueryAtAnyLevel) ?? false)

  let conn = try source.connect(
    sort: useCap ? nil : ast.orderBy!, filters: ast.where, splitEditKeys: splitEditKeys)
  var end: any Input = delegate.decorateSourceInput(conn, queryID: queryID)
  end = delegate.decorateInput(end, name: "\(name):source(\(ast.table))")
  let fullyAppliedFilters = conn.fullyAppliedFilters

  if let start = ast.start {
    let skip = Skip(end, start)
    delegate.addEdge(end, skip)
    end = delegate.decorateInput(skip, name: "\(name):skip)")
  }

  var takeGate: TakeGate?
  if ast.limit != nil && !useCap {
    let gate = TakeGate(end)
    delegate.addEdge(end, gate)
    end = delegate.decorateInput(gate, name: "\(name):take-gate")
    takeGate = gate
  }

  // The parent indexes of the EXISTS joins, kept by a JoinIndexTap after
  // the limit.
  var existsParentIndexes: [JoinIndex] = []
  for csq in csqConditions where csq.flip != true {
    let parentIndex = JoinIndex(csq.related.correlation.parentField, end.getSchema().primaryKey)
    existsParentIndexes.append(parentIndex)
    var related = csq.related
    related.subquery.limit = Double(
      related.system == .permissions ? permissionsExistsLimit : existsLimit)
    end = try applyCorrelatedSubQuery(
      related, delegate, queryID, end, name, fromCondition: true, parentPartitionKey: nil,
      boundProvider: takeGate, exists: ExistsJoin(op: csq.op, parentIndex: parentIndex))
  }

  if let w = ast.where, !fullyAppliedFilters || delegate.applyFiltersAnyway {
    end = try applyWhere(
      end, w, delegate, name, partitionKey, takeGate, &existsParentIndexes, trackIndexes: true)
  }

  if let limitValue = ast.limit {
    guard let limit = Int(exactly: limitValue), limit >= 0 else {
      throw PipelineError("Invalid limit \(JSNumber.format(limitValue))")
    }
    if useCap {
      let cap = Cap(end, limit: limit, partitionKey: partitionKey)
      delegate.addEdge(end, cap)
      end = delegate.decorateInput(cap, name: "\(name):cap")
    } else {
      let take = try Take(end, limit: limit, partitionKey: partitionKey)
      delegate.addEdge(end, take)
      end = delegate.decorateInput(take, name: "\(name):take")
      if let takeGate {
        takeGate.setBoundProvider(take)
        take.setTakeGate(takeGate)
      }
    }
  }

  if !existsParentIndexes.isEmpty {
    let tap = JoinIndexTap(end, existsParentIndexes)
    delegate.addEdge(end, tap)
    end = delegate.decorateInput(tap, name: "\(name):join-index")
  }

  if ast.groupBy != nil {
    // A grouping, compute mode: a distinct is a GroupBy with a count, which
    // a view doesn't show.
    if ast.start != nil || ast.limit != nil || ast.related != nil {
      throw PipelineError("groupBy does not support start, limit or related")
    }
    let groupBy = try GroupBy(
      end, ordering: groupOrdering(ast), tableName: groupTableName(queryID), try reducerOf(ast))
    delegate.addEdge(end, groupBy)
    return delegate.decorateInput(groupBy, name: "\(name):groupBy")
  }

  if let aggregate = ast.aggregate {
    // A top-level aggregate, compute mode: one row, emitted to
    // `aggregate:<queryID>`, reducing the rows that survive `where`, `start`
    // and `limit`, so `limit(10).count()` counts at most 10 rows, as in SQL.
    if aggregate.distinct != nil {
      // A count of the distinct combinations counts a GroupBy's groups.
      if ast.start != nil || ast.limit != nil {
        throw PipelineError("a count of distinct values does not support start or limit")
      }
      let groupBy = try GroupBy(
        end, ordering: groupOrdering(ast), tableName: groupTableName(queryID),
        try Reducer(AST.Aggregate(.count)))
      delegate.addEdge(end, groupBy)
      end = delegate.decorateInput(groupBy, name: "\(name):groupBy")
    }
    let agg = try Aggregate(
      end, groupKey: [], aggregate.distinct == nil ? aggregate : AST.Aggregate(.count),
      tableName: topLevelAggregateTableName(queryID))
    delegate.addEdge(end, agg)
    return delegate.decorateInput(agg, name: "\(name):aggregate")
  }

  if let related = ast.related {
    // Dedupe by alias, last one wins, keeping the first one's position.
    var order: [String] = []
    var byAlias: [String: AST.CorrelatedSubquery] = [:]
    for csq in related {
      let alias = csq.subquery.alias ?? ""
      if byAlias[alias] == nil { order.append(alias) }
      byAlias[alias] = csq
    }
    for alias in order {
      end = try applyCorrelatedSubQuery(
        byAlias[alias]!, delegate, queryID, end, name, fromCondition: false,
        parentPartitionKey: partitionKey)
    }
  }
  return end
}

func applyWhere(
  _ input: any Input,
  _ condition: AST.Condition,
  _ delegate: any BuilderDelegate,
  _ name: String,
  _ parentPartitionKey: [String]?,
  _ boundProvider: (any TakeBoundProvider)?,
  _ existsParentIndexes: inout [JoinIndex],
  trackIndexes: Bool
) throws(PipelineError) -> any Input {
  if !conditionIncludesFlippedSubqueryAtAnyLevel(condition) {
    return try buildFilterPipeline(
      input, delegate,
      { (filterInput) throws(PipelineError) in
        try applyFilter(filterInput, condition, delegate, name)
      },
      transformFilters(condition).filters)
  }
  return try applyFilterWithFlips(
    input, condition, delegate, name, parentPartitionKey, boundProvider, &existsParentIndexes,
    trackIndexes: trackIndexes)
}

func applyFilterWithFlips(
  _ input: any Input,
  _ condition: AST.Condition,
  _ delegate: any BuilderDelegate,
  _ name: String,
  _ parentPartitionKey: [String]?,
  _ boundProvider: (any TakeBoundProvider)?,
  _ existsParentIndexes: inout [JoinIndex],
  trackIndexes: Bool
) throws(PipelineError) -> any Input {
  var end = input
  switch condition {
  case .simple:
    preconditionFailure("Simple conditions cannot have flips")
  case .and(let conditions):
    let (withFlipped, withoutFlipped) = partitionBranches(
      conditions, conditionIncludesFlippedSubqueryAtAnyLevel)
    if !withoutFlipped.isEmpty {
      let andCondition = AST.Condition.and(withoutFlipped)
      end = try buildFilterPipeline(
        input, delegate,
        { (filterInput) throws(PipelineError) in
          try applyAnd(filterInput, withoutFlipped, delegate, name)
        },
        transformFilters(andCondition).filters)
    }
    precondition(!withFlipped.isEmpty, "Impossible to have no flips here")
    for cond in withFlipped {
      end = try applyFilterWithFlips(
        end, cond, delegate, name, parentPartitionKey, boundProvider, &existsParentIndexes,
        trackIndexes: trackIndexes)
    }
  case .or(let conditions):
    let (withFlipped, withoutFlipped) = partitionBranches(
      conditions, conditionIncludesFlippedSubqueryAtAnyLevel)
    precondition(!withFlipped.isEmpty, "Impossible to have no flips here")
    let ufo = UnionFanOut(end)
    delegate.addEdge(end, ufo)
    end = delegate.decorateInput(ufo, name: "\(name):ufo")
    var branches: [any Input] = []
    if !withoutFlipped.isEmpty {
      let orCondition = AST.Condition.or(withoutFlipped)
      branches.append(
        try buildFilterPipeline(
          end, delegate,
          { (filterInput) throws(PipelineError) in
            try applyOr(filterInput, withoutFlipped, delegate, name)
          },
          transformFilters(orCondition).filters))
    }
    for cond in withFlipped {
      branches.append(
        try applyFilterWithFlips(
          end, cond, delegate, name, parentPartitionKey, boundProvider, &existsParentIndexes,
          trackIndexes: trackIndexes))
    }
    let ufi = UnionFanIn(ufo, branches)
    for branch in branches { delegate.addEdge(branch, ufi) }
    end = delegate.decorateInput(ufi, name: "\(name):ufi")
  case .correlatedSubquery(let sq, _, _, _):
    let child = try buildPipelineInternal(
      sq.subquery, delegate, "", "\(name).\(sq.subquery.alias ?? "")",
      partitionKey: sq.correlation.childField, isNonFlippedExistsChild: false)
    var parentIndex: JoinIndex?
    if trackIndexes {
      let index = JoinIndex(
        sq.correlation.parentField, end.getSchema().primaryKey, parentPartitionKey)
      existsParentIndexes.append(index)
      parentIndex = index
    }
    guard let alias = sq.subquery.alias else { preconditionFailure("Subquery must have an alias") }
    let flippedJoin = FlippedJoin(
      parent: end, child: child, parentKey: sq.correlation.parentField,
      childKey: sq.correlation.childField, relationshipName: alias, hidden: sq.hidden ?? false,
      system: sq.system ?? .client, parentPartitionKey: parentPartitionKey,
      boundProvider: boundProvider, parentIndex: parentIndex)
    delegate.addEdge(end, flippedJoin)
    delegate.addEdge(child, flippedJoin)
    end = delegate.decorateInput(flippedJoin, name: "\(name):flipped-join(\(alias))")
  }
  return end
}

func applyFilter(
  _ input: any FilterInput, _ condition: AST.Condition, _ delegate: any BuilderDelegate,
  _ name: String
) throws(PipelineError) -> any FilterInput {
  switch condition {
  case .and(let cs): return try applyAnd(input, cs, delegate, name)
  case .or(let cs): return try applyOr(input, cs, delegate, name)
  case .correlatedSubquery(let related, let op, _, _):
    return applyCorrelatedSubqueryCondition(input, related, op, delegate, name)
  case .simple:
    return try applySimpleCondition(input, delegate, condition)
  }
}

func applyAnd(
  _ input: any FilterInput, _ conditions: [AST.Condition], _ delegate: any BuilderDelegate,
  _ name: String
) throws(PipelineError) -> any FilterInput {
  // The conditions without subqueries go first, so that a pushed row they
  // reject never costs a subquery's fetch. Within each group, the conditions
  // keep the order the query lists them in.
  let (subqueryConditions, otherConditions) = groupSubqueryConditions(conditions)
  var input = input
  for c in otherConditions + subqueryConditions {
    input = try applyFilter(input, c, delegate, name)
  }
  return input
}

func applyOr(
  _ input: any FilterInput, _ conditions: [AST.Condition], _ delegate: any BuilderDelegate,
  _ name: String
) throws(PipelineError) -> any FilterInput {
  let (subqueryConditions, otherConditions) = groupSubqueryConditions(conditions)
  // Without subqueries no fan-out is needed.
  if subqueryConditions.isEmpty {
    let filter = Filter(input, try createPredicate(.or(otherConditions)))
    delegate.addEdge(input, filter)
    return filter
  }
  let fanOut = FanOut(input)
  delegate.addEdge(input, fanOut)
  var branches: [any FilterInput] = []
  for c in subqueryConditions { branches.append(try applyFilter(fanOut, c, delegate, name)) }
  if !otherConditions.isEmpty {
    let filter = Filter(fanOut, try createPredicate(.or(otherConditions)))
    delegate.addEdge(fanOut, filter)
    branches.append(filter)
  }
  let ret = FanIn(fanOut, branches)
  for branch in branches { delegate.addEdge(branch, ret) }
  fanOut.setFanIn(ret)
  return ret
}

func groupSubqueryConditions(
  _ conditions: [AST.Condition]
) -> (
  subquery: [AST.Condition], other: [AST.Condition]
) {
  var subquery: [AST.Condition] = []
  var other: [AST.Condition] = []
  for c in conditions {
    if isNotAndDoesNotContainSubquery(c) { other.append(c) } else { subquery.append(c) }
  }
  return (subquery, other)
}

func isNotAndDoesNotContainSubquery(_ condition: AST.Condition) -> Bool {
  switch condition {
  case .correlatedSubquery: false
  case .simple: true
  case .and(let cs), .or(let cs): cs.allSatisfy(isNotAndDoesNotContainSubquery)
  }
}

func applySimpleCondition(
  _ input: any FilterInput, _ delegate: any BuilderDelegate, _ condition: AST.Condition
) throws(PipelineError) -> any FilterInput {
  let filter = Filter(input, try createPredicate(condition))
  if case .simple(let op, let left, let right) = condition {
    _ = delegate.decorateFilterInput(
      filter, name: "\(valuePosName(left)):\(op.rawValue):\(valuePosName(right))")
  }
  delegate.addEdge(input, filter)
  return filter
}

func valuePosName(_ v: AST.ValuePosition) -> String {
  switch v {
  case .static(_, .single(let f)): f
  case .static(_, .path(let p)): p.joined(separator: ",")
  case .literal(let value): JSString.from(value)
  case .column(let name): name
  case .json(let column, let path): AST.formatJSONPath(column, path)
  }
}

func applyCorrelatedSubQuery(
  _ sq: AST.CorrelatedSubquery,
  _ delegate: any BuilderDelegate,
  _ queryID: String,
  _ end: any Input,
  _ name: String,
  fromCondition: Bool,
  parentPartitionKey: [String]?,
  boundProvider: (any TakeBoundProvider)? = nil,
  exists: ExistsJoin? = nil
) throws(PipelineError) -> any Input {
  // Only omitted for conditions: `related` with `limit(0)` still gets an
  // empty array.
  if sq.subquery.limit == 0 && fromCondition { return end }
  guard let alias = sq.subquery.alias else { preconditionFailure("Subquery must have an alias") }
  if let aggregate = sq.aggregate, delegate.aggregatesFromSource {
    // The precomputed rows, one per parent, keyed by the correlation columns
    // under the server's names.
    if aggregate.distinct != nil {
      throw PipelineError("a count of distinct values is not supported in a relationship yet")
    }
    let childKey = delegate.aggregateKeyColumns(sq.subquery.table, sq.correlation.childField)
    // The server builds its operator with these names and rejects a
    // collision; so does the client.
    for column in childKey { try assertNotSyntheticColumn(column) }
    let child = try aggregateFromSource(sq, aggregate, childKey, delegate, queryID, name)
    let join = Join(
      parent: end, child: child, parentKey: sq.correlation.parentField, childKey: childKey,
      relationshipName: alias, hidden: sq.hidden ?? false, system: sq.system ?? .client,
      parentPartitionKey: fromCondition ? nil : parentPartitionKey, boundProvider: boundProvider,
      exists: exists)
    delegate.addEdge(end, join)
    delegate.addEdge(child, join)
    return delegate.decorateInput(join, name: "\(name):join(\(alias))")
  }
  var child = try buildPipelineInternal(
    sq.subquery, delegate, queryID, childPipelineName(name, sq),
    partitionKey: sq.correlation.childField, isNonFlippedExistsChild: fromCondition)
  if let aggregate = sq.aggregate {
    // An aggregate relationship, compute mode: an Aggregate reduces the
    // child rows to one row per parent, carrying the correlation key, so the
    // Join routes it as it would the children.
    if aggregate.distinct != nil {
      throw PipelineError("a count of distinct values is not supported in a relationship yet")
    }
    let aggName = "\(name):aggregate(\(alias))"
    var aggregated = aggregate
    if let dest = sq.subquery.related?.first {
      // A junction aggregate: the field lives on the destination, one hop
      // past the junction row. LiftField copies it (or its JSON leaf) onto
      // the junction row. `count` never takes this path: it is a plain
      // count over the junction.
      guard let destAlias = dest.subquery.alias, let field = aggregate.field else {
        preconditionFailure("a junction aggregate needs a destination alias and a field")
      }
      let lift = LiftField(
        child, sourceRelationship: destAlias, field: field,
        jsonAggregate: aggregate.path == nil ? nil : aggregate)
      delegate.addEdge(child, lift)
      child = lift
      aggregated = AST.Aggregate(aggregate.fn, field: liftedFieldColumn)
    }
    let agg = try Aggregate(
      child, groupKey: sq.correlation.childField, aggregated,
      tableName: aggregateTableName(queryID, sq, parentName: name))
    delegate.addEdge(child, agg)
    child = delegate.decorateInput(agg, name: aggName)
  }
  let join = Join(
    parent: end, child: child, parentKey: sq.correlation.parentField,
    childKey: sq.correlation.childField, relationshipName: alias, hidden: sq.hidden ?? false,
    system: sq.system ?? .client, parentPartitionKey: fromCondition ? nil : parentPartitionKey,
    boundProvider: boundProvider, exists: exists)
  delegate.addEdge(end, join)
  delegate.addEdge(child, join)
  return delegate.decorateInput(join, name: "\(name):join(\(alias))")
}

func applyCorrelatedSubqueryCondition(
  _ input: any FilterInput,
  _ related: AST.CorrelatedSubquery,
  _ op: AST.CorrelatedSubqueryOperator,
  _ delegate: any BuilderDelegate,
  _ name: String
) -> any FilterInput {
  if related.subquery.limit == 0 {
    let result = op != .exists
    let filter = Filter(input) { _ in result }
    delegate.addEdge(input, filter)
    return filter
  }
  let alias = related.subquery.alias!
  let exists = Exists(input, alias, related.correlation.parentField, op)
  delegate.addEdge(input, exists)
  return delegate.decorateFilterInput(exists, name: "\(name):exists(\(alias))")
}

func gatherCorrelatedSubqueryQueryConditions(_ condition: AST.Condition?) -> [CSQCondition] {
  var csqs: [CSQCondition] = []
  func gather(_ c: AST.Condition) {
    switch c {
    case .correlatedSubquery(let related, let op, let flip, _):
      csqs.append(CSQCondition(related: related, op: op, flip: flip))
    case .and(let cs), .or(let cs):
      for x in cs { gather(x) }
    case .simple:
      break
    }
  }
  if let condition { gather(condition) }
  return csqs
}

/// Suffixes the aliases of a where's subqueries with a counter so that
/// each gets its own relationship.
func uniquifyCorrelatedSubqueryConditionAliases(_ ast: AST) -> AST {
  guard let w = ast.where else { return ast }
  switch w {
  case .and, .or: break
  default: return ast
  }
  var count = 0
  func uniquify(_ c: AST.Condition) -> AST.Condition {
    switch c {
    case .simple: return c
    case .correlatedSubquery(var related, let op, let flip, let scalar):
      related.subquery.alias = (related.subquery.alias ?? "") + "_" + String(count)
      count += 1
      return .correlatedSubquery(related: related, op: op, flip: flip, scalar: scalar)
    case .and(let cs): return .and(cs.map(uniquify))
    case .or(let cs): return .or(cs.map(uniquify))
    }
  }
  var result = ast
  result.where = uniquify(w)
  return result
}

func conditionIncludesFlippedSubqueryAtAnyLevel(_ cond: AST.Condition) -> Bool {
  switch cond {
  case .correlatedSubquery(_, _, let flip, _): flip ?? false
  case .and(let cs), .or(let cs): cs.contains(where: conditionIncludesFlippedSubqueryAtAnyLevel)
  case .simple: false
  }
}

func partitionBranches(
  _ conditions: [AST.Condition], _ predicate: (AST.Condition) -> Bool
) -> (
  [AST.Condition], [AST.Condition]
) {
  var matched: [AST.Condition] = []
  var notMatched: [AST.Condition] = []
  for c in conditions {
    if predicate(c) { matched.append(c) } else { notMatched.append(c) }
  }
  return (matched, notMatched)
}

/// `completeOrdering`: appends missing primary key columns to every
/// ordering in the AST.
func completeOrdering(
  _ ast: AST, _ getPrimaryKey: (String) throws(PipelineError) -> [String]
) throws(PipelineError) -> AST {
  let primaryKey = try getPrimaryKey(ast.table)
  var result = ast
  if let related = ast.related {
    var out: [AST.CorrelatedSubquery] = []
    for r in related {
      var c = r
      c.subquery = try completeOrdering(r.subquery, getPrimaryKey)
      out.append(c)
    }
    result.related = out
  }
  if let w = ast.where {
    result.where = try completeOrderingInCondition(w, getPrimaryKey)
  }
  result.orderBy = addPrimaryKeys(primaryKey, ast.orderBy)
  return result
}

private func completeOrderingInCondition(
  _ c: AST.Condition, _ getPrimaryKey: (String) throws(PipelineError) -> [String]
) throws(PipelineError) -> AST.Condition {
  switch c {
  case .simple: return c
  case .correlatedSubquery(var related, let op, let flip, let scalar):
    related.subquery = try completeOrdering(related.subquery, getPrimaryKey)
    return .correlatedSubquery(related: related, op: op, flip: flip, scalar: scalar)
  case .and(let cs):
    var out: [AST.Condition] = []
    for x in cs { out.append(try completeOrderingInCondition(x, getPrimaryKey)) }
    return .and(out)
  case .or(let cs):
    var out: [AST.Condition] = []
    for x in cs { out.append(try completeOrderingInCondition(x, getPrimaryKey)) }
    return .or(out)
  }
}

func addPrimaryKeys(_ primaryKey: [String], _ orderBy: AST.Ordering?) -> AST.Ordering {
  let orderBy = orderBy ?? []
  var toAdd = primaryKey
  var seen = Set<String>()
  toAdd = toAdd.filter { seen.insert($0).inserted }
  for part in orderBy { toAdd.removeAll { $0 == part.field } }
  if toAdd.isEmpty { return orderBy }
  return orderBy + toAdd.map { AST.OrderPart($0, .asc) }
}

/// The prefix of the synthetic tables aggregate rows are streamed to
/// (`AGGREGATE_TABLE_PREFIX` in `zero-protocol/src/aggregate-table.ts`).
package let aggregateTablePrefix = "aggregate:"

/// `childPipelineName`: the parent's pipeline name, a `.`, and the escaped
/// alias. An alias can be any string, so it is escaped to keep the path
/// unambiguous and free of the `/` and `:` a table name must not contain.
func childPipelineName(_ name: String, _ sq: AST.CorrelatedSubquery) -> String {
  name + "." + encodeURIComponent(sq.subquery.alias ?? "", escapingDots: true)
}

/// `aggregateTableName`: `aggregate:<queryID>:<alias path>`, the table of an
/// aggregate relationship's rows. `parentName` is the parent's pipeline name.
package func aggregateTableName(
  _ queryID: String, _ sq: AST.CorrelatedSubquery, parentName: String = ""
) -> String {
  aggregateTablePrefix + queryID + ":" + String(childPipelineName(parentName, sq).dropFirst())
}

/// `topLevelAggregateTableName`: `aggregate:<queryID>`.
package func topLevelAggregateTableName(_ queryID: String) -> String {
  aggregateTablePrefix + queryID
}

/// `groupTableName`: `aggregate:<queryID>:#group`, the table of a grouped
/// query's rows. An escaped alias never has a `#`.
package func groupTableName(_ queryID: String) -> String {
  aggregateTablePrefix + queryID + ":#group"
}

/// `isAggregateTableName`: a synthetic aggregate table, of any kind.
package func isAggregateTableName(_ name: String) -> Bool {
  name.utf8.starts(with: aggregateTablePrefix.utf8)
}

/// `isTopLevelAggregateTableName`: `aggregate:<queryID>`, with no further
/// `:`, unlike a relationship aggregate's or a grouped query's.
package func isTopLevelAggregateTableName(_ name: String) -> Bool {
  isAggregateTableName(name)
    && !name.utf8.dropFirst(aggregateTablePrefix.utf8.count).contains(UInt8(ascii: ":"))
}

/// `isKeyedAggregateTableName`: a table whose rows `_0_key` alone keys: a
/// top-level aggregate's or a grouped query's.
package func isKeyedAggregateTableName(_ name: String) -> Bool {
  isTopLevelAggregateTableName(name)
    || (isAggregateTableName(name) && name.utf8.reversed().starts(with: ":#group".utf8.reversed()))
}

/// `reducerOf`: what a grouped query reduces each group to, its aggregate or
/// a count.
func reducerOf(_ ast: AST) throws(PipelineError) -> Reducer {
  try Reducer(ast.aggregate ?? AST.Aggregate(.count))
}

/// `groupViewInput`: the input of a grouped query's view: its rows reduced
/// to the group columns and, for a `groupBy()` with an aggregate, the value
/// under the function's name, by the names of the pipeline's AST.
package func groupViewInput(
  _ input: any Input, _ ast: AST, _ delegate: any BuilderDelegate
)
  throws(PipelineError) -> any Input
{
  let viewNames = delegate.mapAst(ast).groupBy ?? []
  let names =
    delegate.aggregatesFromSource ? inputNames(ast, delegate, ast.groupBy ?? []) : viewNames
  return try GroupProjection(
    input, columns: zip(viewNames, names).map { ($0, $1) }, valueName: ast.aggregate?.fn.rawValue)
}

/// `inputNames`: the names a grouped query's input rows have `columns`
/// under: the query's, or the server's for a synced client.
func inputNames(_ ast: AST, _ delegate: any BuilderDelegate, _ columns: [String]) -> [String] {
  delegate.aggregatesFromSource ? delegate.aggregateKeyColumns(ast.table, columns) : columns
}

/// `renameColumns`: `columns` with each of `from` named as the same
/// position of `to`.
func renameColumns(
  _ columns: [String: ColumnSchema], _ from: [String], _ to: [String]
) -> [(String, ColumnSchema)] {
  columns.sorted { StringCompare.utf16Less($0.key, $1.key) }.map { name, schema in
    (from.firstIndex(of: name).map { to[$0] } ?? name, schema)
  }
}

/// The source mode of an aggregate relationship: reads the rows the server
/// computed from `aggregate:<queryID>:<alias path>`, provisioned with the
/// child's column types, and registers how a child row's mutation moves
/// them when the row alone can tell.
func aggregateFromSource(
  _ sq: AST.CorrelatedSubquery, _ aggregate: AST.Aggregate, _ childKey: [String],
  _ delegate: any BuilderDelegate, _ queryID: String, _ name: String
) throws(PipelineError) -> any Input {
  let table = aggregateTableName(queryID, sq, parentName: name)
  guard let childSource = delegate.getSource(sq.subquery.table) else {
    throw PipelineError("Source not found: \(sq.subquery.table)")
  }
  // A junction aggregate's field is on the destination, one hop past the
  // junction rows that hold the key.
  var inputColumns = childSource.tableSchema.columns
  let isJunction = !(sq.subquery.related ?? []).isEmpty
  if isJunction, let dest = sq.subquery.related?.first?.subquery.table {
    guard let destSource = delegate.getSource(dest) else {
      throw PipelineError("Source not found: \(dest)")
    }
    inputColumns.merge(destSource.tableSchema.columns) { $1 }
  }
  let (clientColumns, _) = try aggregateSourceSchema(
    inputColumns, groupKey: sq.correlation.childField, aggregate)
  let columns = renameColumns(clientColumns, sq.correlation.childField, childKey)
  // Optimism only for count, sum and avg of a direct, unbounded relationship
  // whose `where` a child row alone decides: otherwise the server's value
  // stands until it sends another.
  var optimistic: OptimisticAggregate?
  if !isJunction && aggregate.fn.isInvertible && sq.subquery.limit == nil
    && sq.subquery.start == nil, let predicate = try perRowPredicate(sq.subquery.where)
  {
    optimistic = OptimisticAggregate(
      aggregateTable: table, table: sq.subquery.table, childField: sq.correlation.childField,
      keyField: childKey, aggregate: aggregate, predicate: predicate, grouped: false)
  }
  guard
    let source = delegate.getAggregateSource(
      table, columns: columns, primaryKey: childKey, optimistic: optimistic)
  else { throw PipelineError("Aggregate source not found: \(table)") }
  let conn = try source.connect(
    sort: childKey.map { AST.OrderPart($0, .asc) }, filters: nil, splitEditKeys: nil)
  return delegate.decorateInput(
    delegate.decorateSourceInput(conn, queryID: queryID),
    name: "\(name):aggregateSource(\(sq.subquery.alias ?? ""))")
}

/// A `where` compiled to a predicate on a row alone: `.some(nil)` when there
/// is none, nil when it has a subquery, which a row alone can't judge.
func perRowPredicate(_ condition: AST.Condition?) throws(PipelineError) -> RowPredicate?? {
  guard let condition else { return .some(nil) }
  let transformed = transformFilters(condition)
  guard !transformed.conditionsRemoved, let filters = transformed.filters else { return nil }
  return .some(try createPredicate(filters))
}

/// `groupFromSource`: a synced client reads a grouped query's rows from the
/// source the server streams them to.
func groupFromSource(
  _ ast: AST, _ delegate: any BuilderDelegate, _ queryID: String, _ name: String
) throws(PipelineError) -> any Input {
  guard let tableSource = delegate.getSource(ast.table) else {
    throw PipelineError("Source not found: \(ast.table)")
  }
  let reducer = try reducerOf(ast)
  // The group columns and the aggregated field, under the server's names.
  var columns = ast.groupBy ?? []
  if let field = reducer.aggregate.field, !columns.contains(field) { columns.append(field) }
  let names = inputNames(ast, delegate, columns)
  func inputName(_ column: String) -> String { names[columns.firstIndex(of: column)!] }
  var inputColumns: [String: ColumnSchema] = [:]
  for column in columns {
    inputColumns[inputName(column)] = tableSource.tableSchema.columns[column]
  }
  var serverAggregate = reducer.aggregate
  serverAggregate.field = serverAggregate.field.map(inputName)
  let ordering = groupOrdering(ast).map { AST.OrderPart(inputName($0.field), $0.direction) }
  let (sourceColumns, primaryKey, sort) = try groupSourceSchema(
    inputColumns, ordering, serverAggregate)
  let table = groupTableName(queryID)
  guard
    let source = delegate.getAggregateSource(
      table, columns: sourceColumns.sorted { StringCompare.utf16Less($0.key, $1.key) }.map { $0 },
      primaryKey: primaryKey,
      optimistic: try groupOptimisticDelta(ast, reducer, table, inputName))
  else { throw PipelineError("Group source not found: \(table)") }
  let conn = try source.connect(sort: sort, filters: nil, splitEditKeys: nil)
  return delegate.decorateInput(
    delegate.decorateSourceInput(conn, queryID: queryID), name: "\(name):groupSource")
}

/// `groupOptimisticDelta`: how a mutation of the table's rows moves a
/// grouped query's rows, for count, sum and avg when the `where` can be
/// judged from a row alone.
func groupOptimisticDelta(
  _ ast: AST, _ reducer: Reducer, _ table: String, _ inputName: (String) -> String
) throws(PipelineError) -> OptimisticAggregate? {
  guard reducer.fn.isInvertible, let predicate = try perRowPredicate(ast.where) else {
    return nil
  }
  // In the group's order, which the server's GroupBy keys a row by.
  let columns = groupOrdering(ast).map(\.field)
  return OptimisticAggregate(
    aggregateTable: table, table: ast.table, childField: columns,
    keyField: columns.map(inputName), aggregate: reducer.aggregate, predicate: predicate,
    grouped: true)
}

/// JS's `encodeURIComponent`: every UTF-8 byte but the letters, digits and
/// `-_.!~*'()` as `%XX`; with `escapingDots`, `.` too.
func encodeURIComponent(_ s: String, escapingDots: Bool = false) -> String {
  var out = ""
  for byte in s.utf8 {
    switch byte {
    case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
      UInt8(ascii: "0")...UInt8(ascii: "9"):
      out.unicodeScalars.append(Unicode.Scalar(byte))
    case UInt8(ascii: ".") where !escapingDots:
      out.append(".")
    case UInt8(ascii: "-"), UInt8(ascii: "_"), UInt8(ascii: "!"),
      UInt8(ascii: "~"), UInt8(ascii: "*"), UInt8(ascii: "'"), UInt8(ascii: "("),
      UInt8(ascii: ")"):
      out.unicodeScalars.append(Unicode.Scalar(byte))
    default:
      let hex = Array("0123456789ABCDEF")
      out.append("%")
      out.append(hex[Int(byte >> 4)])
      out.append(hex[Int(byte & 0xF)])
    }
  }
  return out
}
