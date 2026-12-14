import Zero

/// Where `scrollToItem` puts a row in the viewport.
public enum VirtualScrollAlignment: Sendable, Hashable {
  /// The least scroll that brings the row fully into view: none when it
  /// already is. A row taller than the viewport goes to the top.
  case auto
  /// The row's top at the viewport's top.
  case start
  /// The row in the middle of the viewport.
  case center
  /// The row's bottom at the viewport's bottom.
  case end
}

/// Who keeps what's on screen in place when rows above it are added,
/// removed, or change height.
public enum VirtualAnchoring: Sendable, Hashable {
  /// The scroll view does, as SwiftUI's `scrollPosition` does.
  case native
  /// The virtualizer does: it pins a row in view and scrolls by however far
  /// that row moves.
  case manual
}

/// A loaded row to render.
public struct VirtualItem<Row, Key: Hashable> {
  /// The row's position in the list as far as the virtualizer knows it,
  /// counted from the list's start once that's loaded.
  public var index: Int
  public var key: Key
  public var row: Row
}

extension VirtualItem: Sendable where Row: Sendable, Key: Sendable {}

/// Where the list was: what to save so it can be put back
/// (`ScrollHistoryState`).
public struct VirtualScrollState<StartRow: Equatable & Sendable, ListContext: Equatable & Sendable>:
  Equatable, Sendable
{
  /// The page to load: from the row at the top of the viewport.
  public var anchor: VirtualAnchor<StartRow>
  /// How far down the viewport is: into the page's first row, from the
  /// list's start as if the rows above it stood at the estimated row
  /// height. Past the end, as a list stuck to its bottom saves it: the
  /// bottom.
  public var scrollOffset: Double
  public var estimatedTotal: Int
  public var hasReachedStart: Bool
  public var hasReachedEnd: Bool
  /// The list the state is of. A state of another list isn't restored.
  public var listContext: ListContext

  public init(
    anchor: VirtualAnchor<StartRow>, scrollOffset: Double, estimatedTotal: Int,
    hasReachedStart: Bool, hasReachedEnd: Bool, listContext: ListContext
  ) {
    self.anchor = anchor
    self.scrollOffset = scrollOffset
    self.estimatedTotal = estimatedTotal
    self.hasReachedStart = hasReachedStart
    self.hasReachedEnd = hasReachedEnd
    self.listContext = listContext
  }
}

extension VirtualScrollState: Codable where StartRow: Codable, ListContext: Codable {}

/// A rendered row's frame, in content coordinates: from the top of the
/// scroll view's content, which includes the space standing in for the rows
/// above the loaded ones.
public struct VirtualRowFrame {
  public var index: Int
  public var key: AnyHashable
  public var minY: Double
  public var maxY: Double

  public init(index: Int, key: AnyHashable, minY: Double, maxY: Double) {
    self.index = index
    self.key = key
    self.minY = minY
    self.maxY = maxY
  }
}

/// The scroll view a virtualizer drives: the DOM, for zero-virtual's core.
///
/// The host reports every change of its offset with `didScroll()`,
/// including the virtualizer's own `scroll(to:)` and clamping as the content
/// shrinks, as `scrollViewDidScroll` does.
@MainActor
public protocol VirtualHost: AnyObject {
  /// How far the content is scrolled: the viewport's top in content
  /// coordinates.
  var scrollOffset: Double { get }
  /// Scrolls to `offset`, clamped to the content. Calling `didScroll()`
  /// before returning is fine.
  func scroll(to offset: Double)
  /// The viewport's height.
  var viewportHeight: Double { get }
  /// Strips at the viewport's top and bottom that cover rows, such as a
  /// toolbar. `scrollToItem` lines rows up clear of them.
  var viewportInsets: (top: Double, bottom: Double) { get }
  /// The content's height.
  var contentHeight: Double { get }
  /// The rendered rows, in list order.
  func rowFrames() -> [VirtualRowFrame]
  /// A scroll and a new snapshot are applied in the same layout pass, and a
  /// scroll doesn't stop a fling: the list can scroll while it may be
  /// moving. False by default.
  var scrollsWithLayout: Bool { get }
}

extension VirtualHost {
  public var scrollsWithLayout: Bool { false }
}

/// What the list renders (`VirtualizerSnapshot`).
public struct VirtualSnapshot<Row, Key: Hashable> {
  /// The loaded rows.
  public var items: [VirtualItem<Row, Key>]
  /// The height standing in for the rows above the loaded ones.
  public var spaceBefore: Double
  /// The height standing in for the rows below the loaded ones.
  public var spaceAfter: Double
  /// The queries of the loaded rows have their server answers.
  public var complete: Bool
  /// The list has no rows, as far as it's loaded.
  public var rowsEmpty: Bool
  /// The permalink's row doesn't exist.
  public var permalinkNotFound: Bool
  /// How many rows the list has, at least: the loaded ones and those seen
  /// above and below them.
  public var estimatedTotal: Int
  /// How many rows the list has, once both its ends have been seen.
  public var total: Int?
  /// The list has been idle for the settle time.
  public var settled: Bool

  public init() {
    items = []
    spaceBefore = 0
    spaceAfter = 0
    complete = false
    rowsEmpty = true
    permalinkNotFound = false
    estimatedTotal = 0
    total = nil
    settled = false
  }
}

extension VirtualSnapshot: Sendable where Row: Sendable, Key: Sendable {}

/// The options of the paging core (`VirtualizerOptions`).
package struct VirtualizerOptions<
  ListContext: Equatable & Sendable, Row, Key: Hashable, StartRow: Equatable & Sendable
> {
  package var estimatedRowHeight: Double
  package var overscan = 5
  package var anchoring = VirtualAnchoring.manual
  package var rowKey: (Row) -> Key
  package var toStartRow: (Row) -> StartRow
  package var listContext: ListContext
  package var permalinkID: String?
  /// Milliseconds idle before the list is settled.
  package var settleTime: Double = 2000
  package var minPageSize: Int?
  /// A position to start at, as saved from `onScrollStateChange`. Later
  /// restores go through `restore(_:)`.
  package var scrollState: VirtualScrollState<StartRow, ListContext>?
  package var onScrollStateChange: ((VirtualScrollState<StartRow, ListContext>) -> Void)?
  package var onSettled: (() -> Void)?
  /// Follow the bottom while the list is parked there: rows added below, or
  /// a row there growing, scroll into view (`useStickToBottom`).
  package var stickToBottom = false
  /// How near the bottom counts as at it.
  package var stickSlack = 4.0
  /// How many rows the list has, as the app counts them: the space after
  /// the rows stands in for all the rows past them, not only those paged
  /// in so far. Nil: as far as paging has seen.
  package var totalRows: Int?

  package init(
    estimatedRowHeight: Double, rowKey: @escaping (Row) -> Key,
    toStartRow: @escaping (Row) -> StartRow, listContext: ListContext
  ) {
    self.estimatedRowHeight = estimatedRowHeight
    self.rowKey = rowKey
    self.toStartRow = toStartRow
    self.listContext = listContext
  }
}

// One row of loading skeleton above a window opened mid-list.
private let skeletonRows = 1
private let defaultMinPageSize = 50
// Commits a permalink must be reported missing before the list gives up on
// it: the first may still carry the previous lookup's answer.
private let permalinkMissingCommits = 2

/// The paging and anchoring of a virtual list, without its queries or its
/// views: zero-virtual's `ZeroVirtualizer` core. Rows come in through
/// `setRows`, the scroll view through `attach`, and the queries to run are
/// `queryInputs`.
///
/// The host calls `afterUpdate()` once it has rendered a new snapshot,
/// `didScroll()` when the content moves, and `viewportDidResize()`.
@MainActor
package final class VirtualizerCore<
  ListContext: Equatable & Sendable, Row, Key: Hashable, StartRow: Equatable & Sendable
> {
  package typealias Options = VirtualizerOptions<ListContext, Row, Key, StartRow>
  package typealias Anchor = VirtualAnchor<StartRow>
  package typealias ScrollState = VirtualScrollState<StartRow, ListContext>

  private struct Paging {
    var estimatedTotal: Int
    var hasReachedStart: Bool
    var hasReachedEnd: Bool
    var anchor: Anchor
    var listContext: ListContext
  }

  private struct PersistState: Equatable {
    var anchor: Anchor
    var estimatedTotal: Int
    var hasReachedStart: Bool
    var hasReachedEnd: Bool
  }

  private enum Source { case option, imperative }

  /// A scroll to a row that hasn't landed.
  private struct PendingScroll {
    var id: String?
    /// The rendered row's key, when the request named it or a lookup found it.
    var rowKey: AnyHashable?
    var align: VirtualScrollAlignment
    var source: Source
  }

  /// Where the viewport is going: a row (a jump) or an offset (a restore)
  /// owns the position until it lands; a probe is a jump still looking its
  /// row up.
  private enum Target {
    case probe(PendingScroll)
    case row(PendingScroll)
    case offset(Double)

    var isProbe: Bool {
      if case .probe = self { return true }
      return false
    }
  }

  private let scheduler: any Scheduler
  private(set) package var options: Options
  private var rows: RowsSnapshot<Row, StartRow> = .empty
  private var paging: Paging
  private var pageSize: Int
  // Rows the page reads past the page size to reach a viewport far into
  // the space past the loaded rows, as a scroll bar's jump goes: the rows
  // there load in one query, not a page a pass (or a round trip) at a time.
  // Back to none once rows are on screen.
  private var reach = 0
  private(set) package var settled = false

  private var listeners: [Int: () -> Void] = [:]
  private var nextListener = 0
  private var version = 0
  private var cachedSnapshot: (version: Int, snapshot: VirtualSnapshot<Row, Key>)?

  private weak var host: (any VirtualHost)?
  private var programmaticScroll = false
  // The space before the rows changed since the host laid them out: until
  // the next layout moves them back, they aren't where paging would read
  // them.
  private var respaced = false
  // Entry calls under way, and a scroll the host reported during our own
  // write, delivered when the outermost one ends, as a browser delivers the
  // scroll event after the task that wrote the offset.
  private var depth = 0
  private var writing = false
  private var scrollDuringWrite = false

  private var anchorKey: AnyHashable?
  // The reference row's top, in content coordinates.
  private var anchorOffset = 0.0
  // From a reset until the new window's rows are in, or the user scrolls
  // the rows of a jump on screen.
  private var anchorSuppressed = false
  // How far the space before the rows is off its estimate. Rows above the
  // reference row that load, go, or come out another height than estimated
  // would move it; the space takes up the difference instead of a scroll,
  // which would stop a fling. Space short of the estimate is given back with
  // a scroll once the list rests.
  private var spaceAdjust = 0.0
  // How far the space after the rows is off its estimate: rows that leave
  // the window's end, as rows added above push them out of the page, keep
  // the space they were laid out in until the window reaches them again.
  // Their estimate in its place could be shorter, which shrinks the content
  // under a list parked at its end: the view clamps the offset, and what's
  // on screen jumps.
  private var spaceAfterAdjust = 0.0
  // The list opened away from its start (a permalink, a restore) and hasn't
  // been there since: its indexes count from where it opened.
  private var openedAway: Bool
  // With `totalRows`, a list that opened away counts the rows before one of
  // its rows (`indexOf`), and numbers its rows from the list's start: the
  // space before them, at their estimate, is where they are in the list.
  private var counted = false
  private var indexOf: StartRow?
  private var idleTimer: (any ScheduledTimer)?
  // The space is being given back: compensation scrolls.
  private var reconciling = false
  // With `totalRows`, at rest: the space before the rows over their
  // estimate goes in the next pass (`dropSpaceBefore`).
  private var dropOverEstimate = false
  private var settleTimer: (any ScheduledTimer)?
  private var target: Target?
  // The target's position has been applied once: the viewport is where it
  // goes, though its window may not have settled (offline, it never does).
  private var placed = false
  /// A jump or a restore hasn't put the viewport where it goes yet: the
  /// view holds off drawing the rows it opens with until it has.
  package var isLanding: Bool { target != nil && !placed }
  private var permalinkMissing = 0
  // A jump that landed short, clamped at the end of the rows loaded so far:
  // lined up again as rows load past them, until it lines up, the list's
  // own end clamps it, or the user scrolls. Not a target: paging, which
  // loads those rows, carries on.
  private var realign: PendingScroll?
  // A compensation that came up short, clamped at the end of the rows
  // loaded so far, as when rows added above push rows on screen out of the
  // page: the reference row and where it goes, from the viewport's top. It
  // scrolls on as rows load past it, until it's there, the list's own end
  // clamps it, or the user scrolls.
  private var heldShort: (key: AnyHashable, top: Double)?
  // The row a loaded permalink window was opened at, or jumped to, was
  // deleted: the page to load in its place, from the rows on screen, which
  // stay drawn until it's in.
  private var pendingReanchor: Anchor?
  // Where the first row of that page goes, in content coordinates: in the
  // deleted row's place when it was on screen, as the rows below it come up.
  private var carriedFirst: (key: AnyHashable, minY: Double)?

  // A restore not yet applied: from `scrollState` at first, then
  // `restore(_:)`.
  private var pendingRestore: ScrollState?
  private var appliedPermalinkID: String?
  private var lastPersisted: PersistState?
  private var lastWritten: ScrollState?
  private var lastSettleContext: ListContext
  // Whether the list was at the bottom as of the last scroll, so growth
  // since then re-pins it.
  private var stuck = false

  package init(_ options: Options, scheduler: any Scheduler) {
    self.options = options
    self.scheduler = scheduler
    pageSize = Self.minPageSize(options)
    let restore = Self.restorable(options)
    if let restore {
      paging = Paging(
        estimatedTotal: restore.estimatedTotal, hasReachedStart: restore.hasReachedStart,
        hasReachedEnd: restore.hasReachedEnd, anchor: restore.anchor,
        listContext: options.listContext)
    } else if let id = options.permalinkID {
      paging = Self.permalinkPaging(id, options.listContext)
    } else {
      paging = Paging(
        estimatedTotal: skeletonRows, hasReachedStart: false, hasReachedEnd: false, anchor: .top,
        listContext: options.listContext)
    }
    openedAway = restore.map { !$0.hasReachedStart } ?? (options.permalinkID != nil)
    if let id = options.permalinkID, restore == nil {
      target = .row(PendingScroll(id: id, align: .start, source: .option))
    }
    appliedPermalinkID = options.permalinkID
    lastSettleContext = options.listContext
    pendingRestore = restore
  }

  /// Puts the list back where `state` says, as on a navigation back. A
  /// state of another list context is ignored, and so is the one this
  /// core reported last, which is where the list already is.
  package func restore(_ state: ScrollState) {
    guard state.listContext == options.listContext, state != lastWritten else { return }
    pendingRestore = state
    version += 1
  }

  // MARK: - Host-facing surface

  /// Takes new options without notifying.
  package func setOptions(_ new: Options) {
    let old = options
    options = new
    if old.estimatedRowHeight != new.estimatedRowHeight || old.totalRows != new.totalRows {
      version += 1
    }
  }

  /// Takes new rows without notifying.
  package func setRows(_ new: RowsSnapshot<Row, StartRow>) {
    let old = rows
    if let anchor = anchorPastDeletedTarget(old, new) {
      // Paged in from `afterUpdate`, which notifies: these rows stay.
      pendingReanchor = anchor
      return
    }
    pendingReanchor = nil
    let oldSpace = manual && host != nil ? (snapshot.spaceBefore, snapshot.spaceAfter) : nil
    rows = new
    version += 1
    if let oldSpace {
      carrySpace(from: old, oldSpace.0)
      carrySpaceAfter(from: old, oldSpace.1)
    }
  }

  /// Keeps the space after the rows where it was through rows leaving the
  /// window's end: the rows gone, as laid out, stand in it. Any other
  /// change to the window's end goes back to the estimate.
  private func carrySpaceAfter(from old: RowsSnapshot<Row, StartRow>, _ oldSpace: Double) {
    let oldEnd = old.firstRowIndex + old.rowsLength
    let newEnd = rows.firstRowIndex + rows.rowsLength
    guard isListContextCurrent, !noneAfter, !old.rowsEmpty, !rows.rowsEmpty,
      let oldLast = old.rowAt(oldEnd - 1).map(options.rowKey),
      let newLast = rows.rowAt(newEnd - 1).map(options.rowKey)
    else {
      spaceAfterAdjust = 0
      return
    }
    if oldLast == newLast { return }
    guard
      (0..<old.rowsLength).contains(where: {
        old.rowAt(old.firstRowIndex + $0).map(options.rowKey) == newLast
      }), let host, let from = frame(host, key: AnyHashable(newLast)),
      let to = frame(host, key: AnyHashable(oldLast)), to.maxY > from.maxY
    else {
      spaceAfterAdjust = 0
      return
    }
    spaceAfterAdjust = oldSpace + to.maxY - from.maxY - estimatedSpaceAfter
    // The reference row among the rows gone, as when they were the rows on
    // screen: the space they stand in moves with the last row left, so that
    // row is the reference, where it was laid out. Rows added above move it,
    // and the scroll that keeps it in place keeps the rows on screen there.
    if let key = anchorKey, let gone = frame(host, key: key), gone.minY >= from.maxY {
      anchorKey = AnyHashable(newLast)
      anchorOffset -= gone.minY - from.minY
    }
  }

  /// Keeps the space before the rows where it was through new rows: less
  /// the rows added above the first one, by estimate, or more the rows gone
  /// from above it, as laid out, unless the list is at the top. Their
  /// index, which paging renumbers, and the anchor's kind don't move what's
  /// on screen.
  private func carrySpace(from old: RowsSnapshot<Row, StartRow>, _ oldSpace: Double) {
    guard isListContextCurrent, !old.rowsEmpty, !rows.rowsEmpty,
      let oldFirst = old.rowAt(old.firstRowIndex).map(options.rowKey),
      let newFirst = rows.rowAt(rows.firstRowIndex).map(options.rowKey)
    else { return }
    func position(of key: Key, in r: RowsSnapshot<Row, StartRow>) -> Int? {
      for i in 0..<r.rowsLength where r.rowAt(r.firstRowIndex + i).map(options.rowKey) == key {
        return i
      }
      return nil
    }
    var carried: (key: AnyHashable, minY: Double)?
    if rows.anchor == paging.anchor {
      carried = carriedFirst
      carriedFirst = nil
    }
    var space = oldSpace
    if oldFirst == newFirst {
      // Same first row: the space stays as it was.
    } else if let added = position(of: oldFirst, in: rows) {
      space -= Double(added) * rowEstimate
    } else if let removed = position(of: newFirst, in: old) {
      if let host, host.scrollOffset <= 0 {
        // At the top the rows gone were on screen: the rows below come up
        // in their place, as rows added there are revealed. Space kept for
        // them would stand above the first row until the next scroll.
      } else if let host, let from = frame(host, key: AnyHashable(oldFirst)),
        let to = frame(host, key: AnyHashable(newFirst))
      {
        let top = carried?.key == AnyHashable(newFirst) ? carried!.minY : to.minY
        space += top - from.minY
      } else {
        space += Double(removed) * rowEstimate
      }
    } else if !landing, !anchorSuppressed {
      // A page that shares no row with the last one, as paging past its
      // edge into space loads, numbered as the last one was: it goes
      // where the space estimated its rows, a row's estimate each. Taken
      // from the space as it was, not from an estimate: a list opened away
      // from its start keeps a reserve there, which isn't where the rows
      // are. (A jump or a restore numbers its rows anew, and owns the
      // position until it lands.) Paging forward, the rows passed are the
      // last page's, laid out: the next page starts where they end, or
      // the viewport between that and their estimate shows neither page,
      // and paging flips between them.
      let oldEnd = old.firstRowIndex + old.rowsLength
      if rows.firstRowIndex >= oldEnd, let host,
        let from = frame(host, key: AnyHashable(oldFirst)),
        let last = old.rowAt(oldEnd - 1).map(options.rowKey),
        let to = frame(host, key: AnyHashable(last))
      {
        space += to.maxY - from.minY + Double(rows.firstRowIndex - oldEnd) * rowEstimate
      } else {
        space += Double(rows.firstRowIndex - old.firstRowIndex) * rowEstimate
      }
    } else {
      return
    }
    spaceAdjust = space - estimatedSpaceBefore
  }

  /// A permalink window that was loaded and on screen, whose row is now
  /// reported missing: its row was deleted, not a deep link to a row that
  /// never was. The page from the first row on screen that's left, to load
  /// in its place; nil when it's a cold miss, which goes to the top. The
  /// window's own pages needn't have completed: drawn from the rows the
  /// client had, its row was there all the same.
  private func anchorPastDeletedTarget(
    _ old: RowsSnapshot<Row, StartRow>, _ new: RowsSnapshot<Row, StartRow>
  ) -> Anchor? {
    guard isListContextCurrent, case .permalink(let targetIndex, let id) = paging.anchor,
      new.permalinkNotFound, new.lookup?.id == id, old.anchor == paging.anchor,
      !old.rowsEmpty, let host,
      let target = old.rowAt(targetIndex).map({ AnyHashable(options.rowKey($0)) })
    else { return nil }
    let top = host.scrollOffset
    let frames = host.rowFrames()
    guard let first = frames.first(where: { $0.key != target && $0.maxY > top + 0.5 }),
      first.minY < top + host.viewportHeight
    else { return nil }
    // A page forward from the row before it, skipping the deleted one.
    var before = first.index - 1
    var index = first.index
    if before == targetIndex {
      before -= 1
      index -= 1
    }
    let anchor: Anchor
    if before >= old.firstRowIndex, let row = old.rowAt(before) {
      anchor = .forward(index: index, startRow: options.toStartRow(row))
    } else if old.atStart {
      anchor = .top
    } else {
      return nil
    }
    // The rows below a deleted row on screen come up into its place; those
    // above it stay.
    var minY = first.minY
    if let gone = frames.first(where: { $0.key == target }), gone.minY < first.minY,
      gone.maxY > top
    {
      minY = gone.minY
    }
    carriedFirst = (first.key, minY)
    return anchor
  }

  private func reanchorPastDeletedTarget() {
    guard let anchor = pendingReanchor else { return }
    pendingReanchor = nil
    // A jump still landing on the deleted row has nothing to land on.
    if case .permalink(_, let id) = paging.anchor, case .row(let p) = target, p.id == id {
      setTarget(nil)
    }
    if let carriedFirst, manual {
      anchorKey = carriedFirst.key
      anchorOffset = carriedFirst.minY
    }
    setAnchor(anchor)
  }

  /// The queries the rows must answer.
  package var queryInputs: RowsQueryInputs<StartRow> {
    var probe: String?
    if case .probe(let p) = target { probe = p.id }
    return RowsQueryInputs(
      pageSize: pageSize + reach, anchor: effectiveAnchor, settled: settled, probeID: probe,
      indexOf: isListContextCurrent ? indexOf : nil)
  }

  /// Calls `listener` whenever the snapshot or the query inputs change.
  @discardableResult
  package func subscribe(_ listener: @escaping () -> Void) -> () -> Void {
    let id = nextListener
    nextListener += 1
    listeners[id] = listener
    return { [weak self] in self?.listeners[id] = nil }
  }

  /// What to render.
  package var snapshot: VirtualSnapshot<Row, Key> {
    if let cachedSnapshot, cachedSnapshot.version == version { return cachedSnapshot.snapshot }
    let s = buildSnapshot()
    cachedSnapshot = (version, s)
    return s
  }

  /// Drives `host`, replacing any other.
  package func attach(_ host: any VirtualHost) {
    if self.host === host { return }
    detach()
    self.host = host
    measureStuck()
    withNotify { resetSettleTimer() }
  }

  package func isAttached(to host: (any VirtualHost)?) -> Bool { self.host === host }

  package func detach() {
    host = nil
    settleTimer?.cancel()
    settleTimer = nil
    idleTimer?.cancel()
    idleTimer = nil
  }

  /// After the host rendered a new snapshot, or its rows changed height.
  package func afterUpdate() {
    withNotify { afterUpdateImpl() }
  }

  /// The viewport changed size.
  package func viewportDidResize() {
    withNotify {
      repinToBottom()
      evaluate()
    }
  }

  /// The content moved.
  package func didScroll() {
    if writing {
      scrollDuringWrite = true
      return
    }
    onScroll()
  }

  /// Scrolls the row with `id`, the id the single-row query takes, into
  /// view, loading it first if it isn't loaded. A rendered row whose key is
  /// `id` scrolls without a lookup. An id with no row does nothing.
  package func scrollToItem(_ id: String, align: VirtualScrollAlignment = .auto) {
    guard !id.isEmpty else { return }
    withNotify { startOrScroll(PendingScroll(id: id, align: align, source: .imperative)) }
  }

  /// Scrolls the rendered row with `key` into view. A row that isn't
  /// rendered is out of reach: scroll to it by id.
  package func scrollToRow(key: Key, align: VirtualScrollAlignment = .auto) {
    withNotify {
      guard let host, frame(host, key: AnyHashable(key)) != nil else { return }
      setTarget(.row(PendingScroll(rowKey: AnyHashable(key), align: align, source: .imperative)))
      land()
    }
  }

  /// The first loaded row in the viewport.
  package func firstVisibleItem() -> VirtualItem<Row, Key>? { visibleItem(first: true) }

  /// The last loaded row in the viewport.
  package func lastVisibleItem() -> VirtualItem<Row, Key>? { visibleItem(first: false) }

  // MARK: - Requests

  private func startOrScroll(_ request: PendingScroll) {
    if let host, findTarget(host, request) != nil {
      setTarget(.row(request))
      land()
      return
    }
    // A repeat while its page is still loading waits for it.
    if let id = request.id, isListContextCurrent, isTargeting(id), !rows.complete {
      setTarget(.row(request))
      return
    }
    // A loaded list checks the row exists before giving itself up for it.
    if request.rowKey == nil, !paging.anchor.isPermalink, !rows.rowsEmpty, isListContextCurrent {
      setTarget(.probe(request))
      return
    }
    guard let id = request.id else { return }
    setTarget(.row(request))
    anchorKey = nil
    anchorSuppressed = true
    spaceAdjust = 0
    uncount()
    setPaging(Self.permalinkPaging(id, options.listContext))
  }

  // A probe is a query input; other targets aren't.
  private func setTarget(_ new: Target?) {
    if target?.isProbe == true || new?.isProbe == true { version += 1 }
    if new != nil {
      realign = nil
      heldShort = nil
    }
    target = new
    placed = false
  }

  private func resolveProbe() {
    guard case .probe(let probe) = target else { return }
    guard isListContextCurrent else {
      setTarget(nil)
      return
    }
    guard let lookup = rows.lookup, lookup.id == probe.id, lookup.complete else { return }
    guard let row = lookup.row else {
      setTarget(nil)
      return
    }
    var found = probe
    found.rowKey = AnyHashable(options.rowKey(row))
    startOrScroll(found)
  }

  private func findTarget(_ host: any VirtualHost, _ request: PendingScroll) -> VirtualRowFrame? {
    if let id = request.id, let f = frame(host, key: AnyHashable(id)) { return f }
    if let key = request.rowKey { return frame(host, key: key) }
    return nil
  }

  private func frame(_ host: any VirtualHost, key: AnyHashable) -> VirtualRowFrame? {
    host.rowFrames().first { $0.key == key }
  }

  private func afterUpdateImpl() {
    if options.listContext != lastSettleContext {
      lastSettleContext = options.listContext
      resetSettleTimer()
    }
    // Space that takes up rows moving moves them back on the next layout:
    // the rows aren't where paging would read them until then, nor where the
    // scroll that drops the space, delivered once this returns, reads them.
    respaced = measureAndCompensate()
    if dropSpaceBefore() { respaced = true }
    reanchorPastDeletedTarget()
    restoreOrReset()
    updatePageSize()
    land()
    lineUpAgain()
    scrollOnToHeldRow()
    recoverFromMissingPermalink()

    liftAnchorSuppression()
    updatePaging()
    numberFromCount()
    resolveProbe()
    repinToBottom()
    evaluatePaging()
    persist(onlyIfChanged: true)
  }

  // MARK: - Stick to bottom

  private func measureStuck() {
    guard let host else { return }
    stuck = host.contentHeight - host.scrollOffset - host.viewportHeight <= options.stickSlack
  }

  private func repinToBottom() {
    // Nor while a jump looks up its row: it goes where the row is, and
    // following the bottom of the rows there until then pages through
    // them all, a new query each pass, which its lookup waits behind.
    guard options.stickToBottom, stuck, target == nil, let host else { return }
    setScrollOffset(host.contentHeight - host.viewportHeight)
    stuck = true
  }

  // MARK: - Derived

  private static func minPageSize(_ options: Options) -> Int {
    guard let min = options.minPageSize else { return defaultMinPageSize }
    // At most 2^30, so a page query's limit (one more) fits a query limit.
    return makeEven(Swift.min(max(2, min), 1 << 30))
  }

  private static func restorable(_ options: Options) -> ScrollState? {
    guard let state = options.scrollState, state.listContext == options.listContext else {
      return nil
    }
    return state
  }

  private static func permalinkPaging(_ id: String, _ context: ListContext) -> Paging {
    Paging(
      estimatedTotal: skeletonRows, hasReachedStart: false, hasReachedEnd: false,
      anchor: .permalink(index: skeletonRows, id: id), listContext: context)
  }

  private var isListContextCurrent: Bool { paging.listContext == options.listContext }

  // Queries use a new list context at once, before the reset commits.
  private var effectiveAnchor: Anchor {
    if isListContextCurrent { return paging.anchor }
    if let id = options.permalinkID { return .permalink(index: skeletonRows, id: id) }
    return .top
  }

  // How long without a scroll counts as at rest, in milliseconds: longer
  // than the gap between a fling's frames.
  private static var idleTime: Double { 150 }

  private var rowEstimate: Double { max(1, options.estimatedRowHeight) }

  // The space before the rows, as their count estimates it. A list that
  // opened away from its start counts from where it opened, which estimates
  // nothing, so it keeps at least a reserve for the space to take changes
  // above the rows out of. None at the start.
  private var estimatedSpaceBefore: Double {
    if noneBefore { return 0 }
    let estimate = Double(max(0, rows.firstRowIndex)) * rowEstimate
    guard manual, openedAway, !counted, !rows.rowsEmpty else { return estimate }
    return max(estimate, Double(3 * pageSize) * rowEstimate)
  }

  private var manual: Bool { options.anchoring == .manual }

  // No row stands before (after) the rows: the list's start (end), or the
  // client has none there, as a page that came back short says before the
  // server confirms it. Space there would show as a gap until it does; rows
  // that come later go in as rows added there do.
  private var noneBefore: Bool { rows.atStart || rows.nothingBefore }
  private var noneAfter: Bool { rows.atEnd || rows.nothingAfter }

  private var effectiveEstimatedTotal: Int {
    let end = rows.firstRowIndex + rows.rowsLength
    if rows.atEnd && rows.atStart && rows.complete { return rows.rowsLength }
    if let total = options.totalRows { return max(total, end) }
    return max(paging.estimatedTotal, end)
  }

  // The space after the rows, as their count estimates it.
  private var estimatedSpaceAfter: Double {
    if noneAfter { return 0 }
    return Double(max(0, effectiveEstimatedTotal - rows.firstRowIndex - rows.rowsLength))
      * rowEstimate
  }

  private func buildSnapshot() -> VirtualSnapshot<Row, Key> {
    let total = effectiveEstimatedTotal
    let end = rows.firstRowIndex + rows.rowsLength
    var items: [VirtualItem<Row, Key>] = []
    items.reserveCapacity(rows.rowsLength)
    for index in rows.firstRowIndex..<end {
      guard let row = rows.rowAt(index) else { continue }
      items.append(VirtualItem(index: index, key: options.rowKey(row), row: row))
    }
    var s = VirtualSnapshot<Row, Key>()
    s.items = items
    // At the start, space left over from above stands before the first row
    // until the list rests.
    s.spaceBefore = max(0, estimatedSpaceBefore + spaceAdjust)
    s.spaceAfter = noneAfter ? 0 : max(0, estimatedSpaceAfter + spaceAfterAdjust)
    s.complete = rows.complete
    s.rowsEmpty = rows.rowsEmpty
    s.permalinkNotFound = rows.permalinkNotFound
    s.estimatedTotal = total
    s.total =
      rows.atStart && rows.atEnd
      ? rows.rowsLength
      : paging.hasReachedStart && paging.hasReachedEnd ? paging.estimatedTotal : nil
    s.settled = settled
    return s
  }

  private func notify() {
    for listener in listeners.values { listener() }
  }

  private func withNotify(_ body: () -> Void) {
    let before = version
    depth += 1
    body()
    depth -= 1
    if depth == 0, scrollDuringWrite {
      scrollDuringWrite = false
      onScroll()
    }
    if version != before { notify() }
  }

  private func setPaging(_ next: Paging) {
    // Renumbered, the page still reaches the viewport; another page doesn't.
    if next.anchor.with(index: 0) != paging.anchor.with(index: 0) { reach = 0 }
    paging = next
    if next.anchor == .top || next.hasReachedStart {
      openedAway = false
    } else if next.anchor.isPermalink {
      openedAway = true
    }
    version += 1
  }

  private func setAnchor(_ anchor: Anchor, reach: Int = 0) {
    // Paging can pick the same anchor every commit.
    if paging.anchor == anchor {
      if self.reach != reach {
        self.reach = reach
        version += 1
      }
      return
    }
    var next = paging
    next.anchor = anchor
    setPaging(next)
    self.reach = reach
  }

  // MARK: - Geometry

  private func visibleIndexRange(_ host: any VirtualHost) -> (first: Int, last: Int)? {
    let top = host.scrollOffset
    let bottom = top + host.viewportHeight
    var first = Int.max
    var last = Int.min
    for f in host.rowFrames() {
      if f.minY >= bottom { break }
      if f.maxY > top && f.minY < bottom {
        first = min(first, f.index)
        last = max(last, f.index)
      }
    }
    return first == .max ? nil : (first, last)
  }

  private func visibleItem(first: Bool) -> VirtualItem<Row, Key>? {
    guard let host, let range = visibleIndexRange(host) else { return nil }
    let index = first ? range.first : range.last
    return snapshot.items.first { $0.index == index }
  }

  // Scrolls unless already there; whether it wrote.
  @discardableResult
  private func setScrollOffset(_ offset: Double) -> Bool {
    guard let host, host.scrollOffset.rounded() != offset.rounded() else { return false }
    let from = host.scrollOffset
    programmaticScroll = true
    writing = true
    host.scroll(to: offset)
    writing = false
    guard host.scrollOffset != from else {
      // Clamped to where it was: no scroll, and the user's next one isn't
      // ours.
      programmaticScroll = false
      return false
    }
    if depth == 0, scrollDuringWrite {
      scrollDuringWrite = false
      onScroll()
    }
    return true
  }

  // MARK: - Anchoring

  // The first row reaching below the viewport's top, as native anchoring
  // picks it.
  private func refreshAnchor() {
    guard let host else { return }
    let top = host.scrollOffset
    let ref = host.rowFrames().first { $0.maxY > top + 0.5 }
    anchorKey = ref?.key
    anchorOffset = ref?.minY ?? 0
  }

  // The user's scroll keeps the reference row while it's on screen: a row
  // that comes on screen above it, measured only now, grows up from it, not
  // down over the rows that were on screen. Picked at the viewport's top, the
  // reference would be that row, which can come out many times its estimate,
  // as a long message does. Off screen, as after a scroll down, the first
  // row reaching below the top, which was on screen.
  private func keepAnchorOnScreen() {
    guard let host, let key = anchorKey, let f = frame(host, key: key),
      f.maxY > host.scrollOffset + 0.5, f.minY < host.scrollOffset + host.viewportHeight
    else { return refreshAnchor() }
    anchorOffset = f.minY
  }

  private func compensate(_ delta: Double) {
    guard let host else { return }
    anchorOffset += delta
    let wanted = host.scrollOffset + delta
    setScrollOffset(wanted)
    if let key = anchorKey, host.scrollOffset < wanted - 0.5 {
      heldShort = (key, anchorOffset - wanted)
    }
  }

  private func scrollOnToHeldRow() {
    guard let held = heldShort, let host else { return }
    guard manual, isListContextCurrent, target == nil, let f = frame(host, key: held.key) else {
      heldShort = nil
      return
    }
    // As far as the content lets it: a scroll it clamps to where it is
    // isn't one.
    let end = max(0, host.contentHeight - host.viewportHeight)
    let to = max(0, min(f.minY - held.top, end))
    if abs(to - host.scrollOffset) > 0.5 { setScrollOffset(to) }
    let left = f.minY - held.top - host.scrollOffset
    if abs(left) <= 0.5 || rows.atEnd { heldShort = nil }
  }

  /// Keeps the anchor row in place; true when the space before the rows
  /// took up its move, which the next layout applies.
  @discardableResult
  private func measureAndCompensate() -> Bool {
    guard manual, !anchorSuppressed, isListContextCurrent, !landing, let host else {
      return false
    }
    // At the top, rows added above are revealed, not compensated away.
    if host.scrollOffset <= 0 {
      refreshAnchor()
      return false
    }
    guard let key = anchorKey, let ref = frame(host, key: key) else {
      refreshAnchor()
      return false
    }
    let delta = ref.minY - anchorOffset
    defer { reconciling = false }
    if abs(delta) < 0.5 {
      // In place: the reference is the row on screen now, as native
      // anchoring picks it each layout. Picked only at a scroll, it can be a
      // row the rows that loaded above it since have pushed down the screen,
      // and a row above it changing height would move what's above it.
      refreshAnchor()
      return false
    }
    // Taken up by the space before the rows, which moves them back, when
    // it can be: the scroll view isn't touched, so a fling carries on.
    let space = snapshot.spaceBefore - delta
    if !reconciling, space >= 0 {
      spaceAdjust = space - estimatedSpaceBefore
      version += 1
      return true
    }
    compensate(delta)
    return false
  }

  /// At the start nothing stands before the first row: on a host that
  /// scrolls with its layout, space left over there (from rows that came
  /// out shorter, or carried over as the first page arrived) comes out at
  /// once, with a scroll by as much in the same pass, so no frame shows a
  /// gap above the first row, even mid-fling. What the offset can't take,
  /// near the top, is a gap on screen, as after the scroll thumb is dragged
  /// up into the space: it goes too, and the rows below it come up to the
  /// top. With `totalRows`, space over the estimate anywhere goes the same
  /// way once the list rests (`dropOverEstimate`): the scroll bar shows
  /// where the rows are in the list.
  private func dropSpaceBefore() -> Bool {
    if spaceAdjust < 0.5 { dropOverEstimate = false }
    // Not while a jump lands: once it has.
    guard manual, noneBefore || dropOverEstimate, spaceAdjust >= 0.5, isListContextCurrent,
      !landing, let host, host.scrollsWithLayout
    else { return false }
    dropOverEstimate = false
    let removed = spaceAdjust
    let scrolled = min(removed, max(0, host.scrollOffset))
    spaceAdjust = 0
    anchorOffset -= removed
    version += 1
    setScrollOffset(host.scrollOffset - scrolled)
    return true
  }

  // Once scrolling stops, space short of its estimate goes back to it, and
  // the list scrolls by the difference so nothing on screen moves.
  private func resetIdleTimer() {
    idleTimer?.cancel()
    idleTimer = scheduler.schedule(after: Self.idleTime) { [weak self] in
      // Space short of its estimate is given back, for the next change to
      // come out of. Space over it stays, as taking it back shrinks the
      // content under the offset, which the view clamps before the list can
      // scroll; but at the start, where nothing stands before the first row,
      // and with `totalRows`, so the scroll bar shows where the rows are in
      // the list: given back the same way while as much content stands
      // below the viewport, and otherwise, near the end, taken out by the
      // next pass with a scroll by as much (`dropSpaceBefore`).
      guard let self else { return }
      let over = self.spaceAdjust > 0 && !self.noneBefore && self.options.totalRows != nil
      if over, let host = self.host,
        host.contentHeight - host.scrollOffset - host.viewportHeight < self.spaceAdjust
      {
        self.withNotify {
          self.dropOverEstimate = true
          self.version += 1
        }
        return
      }
      guard self.spaceAdjust < 0 || (self.spaceAdjust > 0 && (self.noneBefore || over)) else {
        return
      }
      self.withNotify {
        self.spaceAdjust = 0
        self.reconciling = true
        self.version += 1
      }
    }
  }

  private func liftAnchorSuppression() {
    if anchorSuppressed && rowsSettled {
      anchorSuppressed = false
      refreshAnchor()
    }
  }

  // The rows answer the query as it is now: its anchor and page size.
  private var rowsAnswerQuery: Bool {
    isListContextCurrent && rows.pageSize == pageSize + reach && rows.anchor == paging.anchor
  }

  private var rowsSettled: Bool { rowsAnswerQuery && rows.complete }

  private var landing: Bool {
    guard let target else { return false }
    return !target.isProbe
  }

  private func landed() {
    if !anchorSuppressed { refreshAnchor() }
    // A scroll that lands at the bottom, such as to the latest row, follows
    // from there; one that lands above it doesn't.
    measureStuck()
    persist()
  }

  private func onScroll() {
    let programmatic = programmaticScroll
    programmaticScroll = false
    // The user takes over from a restore, and from a jump on screen: one
    // still settling its rows would put the viewport back on its row.
    if !programmatic, let t = target {
      switch t {
      case .offset: target = nil
      case .row where placed:
        target = nil
        // Its rows are on screen, and the user moves them: what's on screen
        // stays in place from here as rows near it load and come out other
        // heights, as after any scroll. Not once its rows settle: each page
        // the scroll loads is one the server hasn't confirmed yet, so they
        // don't until the scroll stops.
        anchorSuppressed = false
      default: break
      }
    }
    if !programmatic {
      realign = nil
      heldShort = nil
    }
    // Our own scrolls keep it as it was: compensation, or the re-pin.
    if !programmatic { measureStuck() }
    if manual && !programmatic { keepAnchorOnScreen() }
    withNotify {
      resetSettleTimer()
      if manual { resetIdleTimer() }
      evaluate()
      persist()
    }
  }

  private func evaluate() {
    updatePageSize()
    evaluatePaging()
  }

  // MARK: - Settling

  private func resetSettleTimer() {
    if settled {
      settled = false
      version += 1
    }
    settleTimer?.cancel()
    settleTimer = scheduler.schedule(after: options.settleTime) { [weak self] in
      guard let self else { return }
      self.settled = true
      self.version += 1
      self.options.onSettled?()
      self.notify()
    }
  }

  // MARK: - Paging

  // About three viewports of rows.
  private func updatePageSize() {
    let min = Self.minPageSize(options)
    let height = host?.viewportHeight ?? 0
    let rows = (height / rowEstimate).rounded(.up) * 3
    let size = height > 0 ? max(min, makeEven(rows < 0x1p30 ? Int(rows) : 1 << 30)) : min
    if size > pageSize {
      pageSize = size
      version += 1
    }
  }

  // Takes in the loaded window's extent, and renumbers it.
  private func updatePaging() {
    guard rowsAnswerQuery else { return }
    let s = paging
    var anchor = s.anchor
    var total = s.estimatedTotal
    let reachedStart = s.hasReachedStart || rows.atStart
    let reachedEnd = s.hasReachedEnd || rows.atEnd
    if rows.complete {
      let extent =
        rows.atStart && rows.atEnd ? rows.rowsLength : rows.firstRowIndex + rows.rowsLength
      if extent > total { total = extent }
    }
    if !rows.rowsEmpty {
      if rows.firstRowIndex < 0 {
        // Start the window at 0, or a skeleton row down with more above.
        let offset = rows.atStart ? -rows.firstRowIndex : skeletonRows - rows.firstRowIndex
        anchor = anchor.with(index: anchor.index + offset)
        total += offset
      } else if rows.atStart && rows.firstRowIndex > 0 {
        anchor = .top
        total -= rows.firstRowIndex
      }
    } else if rowsSettled, !landing {
      // The rows from the window's start row on are gone, as when they were deleted: page back toward the list's start, as paging, which works from the rows on screen, has none to work from. Zero-virtual stays empty there.
      switch anchor {
      case .forward(let index, let start?): anchor = .backward(index: index, startRow: start)
      case .backward where rows.atStart: anchor = .top
      default: break
      }
    }
    if anchor != s.anchor || total != s.estimatedTotal || reachedStart != s.hasReachedStart
      || reachedEnd != s.hasReachedEnd
    {
      setPaging(
        Paging(
          estimatedTotal: total, hasReachedStart: reachedStart, hasReachedEnd: reachedEnd,
          anchor: anchor, listContext: s.listContext))
    }
  }

  // A list that opened away from its start, with `totalRows`, asks how many
  // rows come before its first row, and numbers its rows from the list's
  // start once it knows: the space before them then stands for the rows
  // above at their estimate, as in a list that opened at its start, and the
  // scroll bar shows where they are in the list. The space goes there once
  // the list rests, with a scroll by as much: nothing on screen moves.
  private func numberFromCount() {
    guard options.totalRows != nil, openedAway, !counted, rowsAnswerQuery, !rows.rowsEmpty
    else { return }
    let first = rows.firstRowIndex
    let loaded = (first..<first + rows.rowsLength).lazy.compactMap { i in
      self.rows.rowAt(i).map { (index: i, start: self.options.toStartRow($0)) }
    }
    guard let asked = indexOf, let row = loaded.first(where: { $0.start == asked }) else {
      // The first row, or another once the one asked about has gone.
      indexOf = loaded.first?.start
      version += 1
      return
    }
    guard let count = rows.rowsBefore, count.start == asked else { return }
    // As rendered, until the rows come back renumbered, and carried as they
    // do.
    let space = snapshot.spaceBefore
    let shift = count.count - row.index
    if shift != 0 {
      var next = paging
      next.anchor = paging.anchor.with(index: paging.anchor.index + shift)
      next.estimatedTotal = max(0, paging.estimatedTotal + shift)
      setPaging(next)
    }
    counted = true
    indexOf = nil
    spaceAdjust = space - estimatedSpaceBefore
    version += 1
    if manual { resetIdleTimer() }
  }

  // The rows count from where the list opened again, as a jump or a
  // restore numbers them.
  private func uncount() {
    counted = false
    if indexOf != nil {
      indexOf = nil
      version += 1
    }
  }

  private func restoreOrReset() {
    let restore = pendingRestore.flatMap { $0.listContext == options.listContext ? $0 : nil }
    let permalinkID = options.permalinkID
    let scrollStateChanged = restore != nil
    let permalinkChanged = permalinkID != appliedPermalinkID

    // Not before a scroll view: the scroll would be lost.
    if (restore != nil || permalinkID != nil) && host == nil { return }

    // A jump outranks a restore.
    if let t = target {
      var jump = false
      switch t {
      case .probe: jump = true
      case .row(let p): jump = p.source == .imperative
      case .offset: break
      }
      if jump {
        if isListContextCurrent && !permalinkChanged {
          pendingRestore = nil
          appliedPermalinkID = permalinkID
          return
        }
        setTarget(nil)
      }
    }

    pendingRestore = nil
    appliedPermalinkID = permalinkID

    if isListContextCurrent && !scrollStateChanged && !permalinkChanged { return }

    if !isListContextCurrent {
      anchorKey = nil
      anchorSuppressed = true
    }
    spaceAdjust = 0

    if case .offset = target { setTarget(nil) }
    if let restore {
      setTarget(.offset(restore.scrollOffset))
      if setScrollOffset(restore.scrollOffset) { anchorKey = nil }
      setPaging(
        Paging(
          estimatedTotal: restore.estimatedTotal, hasReachedStart: restore.hasReachedStart,
          hasReachedEnd: restore.hasReachedEnd, anchor: restore.anchor,
          listContext: options.listContext))
      openedAway = !restore.hasReachedStart
      uncount()
    } else if let permalinkID {
      // A visible permalink row stays put; any other is scrolled to.
      let targetFrame = host.flatMap { frame($0, key: AnyHashable(permalinkID)) }
      var visible = false
      if let host, let f = targetFrame {
        visible = f.maxY > host.scrollOffset && f.minY < host.scrollOffset + host.viewportHeight
      }
      if !visible {
        let request = PendingScroll(id: permalinkID, align: .start, source: .option)
        if targetFrame != nil {
          setTarget(.row(request))
        } else {
          startOrScroll(request)
        }
      }
    } else {
      anchorKey = nil
      setScrollOffset(0)
      setPaging(
        Paging(
          estimatedTotal: 0, hasReachedStart: true, hasReachedEnd: false, anchor: .top,
          listContext: options.listContext))
    }
  }

  // A missing permalink on a cold load has no list to keep: go to the top.
  private func recoverFromMissingPermalink() {
    guard rows.permalinkNotFound, isListContextCurrent,
      case .permalink(_, let id) = paging.anchor, rows.lookup?.id == id
    else {
      permalinkMissing = 0
      return
    }
    permalinkMissing += 1
    if permalinkMissing < permalinkMissingCommits { return }
    permalinkMissing = 0
    setTarget(nil)
    anchorKey = nil
    setPaging(
      Paging(
        estimatedTotal: 0, hasReachedStart: true, hasReachedEnd: false, anchor: .top,
        listContext: options.listContext))
  }

  private func isTargeting(_ id: String) -> Bool {
    if case .permalink(_, let anchorID) = paging.anchor { return anchorID == id }
    return false
  }

  private func alignDelta(
    _ host: any VirtualHost, _ f: VirtualRowFrame, _ align: VirtualScrollAlignment
  ) -> Double {
    let insets = host.viewportInsets
    let top = host.scrollOffset + insets.top
    let bottom = host.scrollOffset + host.viewportHeight - insets.bottom
    switch align {
    case .start: return f.minY - top
    case .end: return f.maxY - bottom
    case .center: return (f.minY + f.maxY) / 2 - (top + bottom) / 2
    case .auto:
      if f.maxY - f.minY > bottom - top || f.minY < top { return f.minY - top }
      if f.maxY > bottom { return f.maxY - bottom }
      return 0
    }
  }

  // Puts the viewport where a jump or restore goes, every commit until its
  // window has settled.
  private func land() {
    guard let target else { return }
    switch target {
    case .probe: return
    case .offset(let offset):
      guard rowsAnswerQuery else { return }
      // The offset counts the rows above the page at the estimate: from
      // its first row, wherever the space as estimated puts it. A restore
      // owns the position, so the space is as estimated: none carried from
      // its first answers, which can leave none at all.
      let adjust = spaceAdjust
      if adjust != 0 {
        spaceAdjust = 0
        version += 1
      }
      let first = host?.rowFrames().first
      setScrollOffset(
        first.map { $0.minY - adjust + offset - Double($0.index) * rowEstimate } ?? offset)
      // Lands once laid out without it.
      if adjust != 0 {
        placed = true
        return
      }
    case .row(let pending):
      guard let moved = landRow(pending) else { return }
      // A host that lays out with its scroll measures the rows it scrolled
      // to only then: the row may have been lined up by an estimate, and is
      // lined up again, measured, in the pass that lays the scroll out.
      if moved, host?.scrollsWithLayout == true {
        placed = true
        return
      }
    }
    placed = true
    if rowsSettled {
      var short: PendingScroll?
      if case .row(let p) = target, let host, let f = findTarget(host, p),
        abs(alignDelta(host, f, p.align)) > 1
      {
        short = p
      }
      setTarget(nil)
      realign = short
      landed()
    }
  }

  /// A jump that landed short scrolls on to its row as the rows loaded past
  /// the ones it was clamped at make room.
  private func lineUpAgain() {
    // Not until the space that took up a move is laid out: the rows aren't
    // where it would line them up from, nor where it would pick the row to
    // hold still from once it scrolls.
    guard let p = realign, target == nil, !respaced, let host else { return }
    guard isListContextCurrent, let f = findTarget(host, p) else {
      realign = nil
      return
    }
    let delta = alignDelta(host, f, p.align)
    if abs(delta) > 1, setScrollOffset(host.scrollOffset + delta) { landed() }
    // Clamped at the list's own end, or lined up: done.
    let left = alignDelta(host, f, p.align)
    if abs(left) <= 1 || (left > 0 && rows.atEnd) || (left < 0 && rows.atStart) {
      realign = nil
    }
  }

  /// Lines the row up; whether it scrolled to, or nil when the row isn't
  /// there.
  private func landRow(_ pending: PendingScroll) -> Bool? {
    if pending.source == .option, pending.id != options.permalinkID {
      setTarget(nil)
      return nil
    }
    guard let host else { return nil }
    var f = findTarget(host, pending)
    if f == nil, pending.rowKey == nil, let id = pending.id {
      // The row's key, once its own page queries have completed.
      if let lookup = rows.lookup, lookup.id == id, let row = lookup.row, rows.complete {
        var found = pending
        found.rowKey = AnyHashable(options.rowKey(row))
        setTarget(.row(found))
        f = frame(host, key: found.rowKey!)
      }
    }
    guard let f else {
      // Don't wait for a row that's missing or whose query is gone.
      let missing = rows.permalinkNotFound && rows.lookup?.id == pending.id
      let abandoned = rows.complete && !(pending.id.map(isTargeting) ?? false)
      if missing || abandoned { setTarget(nil) }
      return nil
    }
    let delta = alignDelta(host, f, pending.align)
    guard abs(delta) > 1 else { return false }
    // Clamped to the content, it can't go all the way.
    let from = host.scrollOffset
    setScrollOffset(from + delta)
    return abs(host.scrollOffset - from) > 1
  }

  private func evaluatePaging() {
    // On the rows the client has, without waiting for the server to confirm
    // them: a round trip a page is slower than a fling. Toward an end the
    // client has no rows past, it waits for the server, which may have some.
    guard rowsAnswerQuery, !rows.rowsEmpty, !programmaticScroll, !landing, !respaced, let host
    else { return }
    let visible = visibleIndexRange(host)
    let threshold = max(options.overscan, nearPageEdgeThreshold(pageSize))

    func updateAnchorForEdge(
      _ targetIndex: Int, _ direction: VirtualDirection, _ offset: Int, reach: Int = 0
    ) {
      let index = boundIndex(targetIndex, rows.firstRowIndex, rows.rowsLength)
      let row = rows.rowAt(index)
      switch direction {
      case .forward where rows.atStart && index == rows.firstRowIndex && offset == 1:
        // The page after the list's first row would drop it: page from the
        // start instead.
        setAnchor(.top, reach: reach)
      case .forward:
        setAnchor(
          .forward(index: index + offset, startRow: row.map(options.toStartRow)), reach: reach)
      case .backward where rows.atEnd && index == rows.firstRowIndex + rows.rowsLength - 1:
        // The page before the list's last row would drop it, and the space
        // estimated in its place moves the bottom: page from the end
        // instead. (Zero-virtual's backward anchor always has a start row.)
        setAnchor(.backward(index: index + 1, startRow: nil), reach: reach)
      case .backward:
        guard let row else { preconditionFailure("a backward page starts at a loaded row") }
        setAnchor(
          .backward(index: index + offset, startRow: options.toStartRow(row)), reach: reach)
      }
    }

    // A page from the rows' edge that takes in the `away` rows the space
    // estimates between it and the viewport's far side, and room past
    // them, up to `maxReachPages` pages.
    func reachFor(_ away: Double) -> Int {
      let rows = Int(min(away / rowEstimate, Double(maxReachPages * pageSize)).rounded(.up))
      return min(makeEven(max(0, rows + 2 * threshold - pageSize)), maxReachPages * pageSize)
    }

    guard let visible else {
      // A jump into the unloaded space pages toward it: from the rows, or,
      // with `totalRows` and the rows counted from the list's start, from
      // the end of the list nearer the viewport, where the space puts it.
      let frames = host.rowFrames()
      guard let first = frames.first, let last = frames.last else { return }
      let bottom = host.scrollOffset + host.viewportHeight
      let ends = options.totalRows != nil && (!openedAway || counted)
      if first.minY >= bottom {
        let away = first.minY - host.scrollOffset
        if host.scrollOffset <= 0 || rows.atStart {
          setAnchor(.top)
        } else if ends, bottom < away {
          setAnchor(.top, reach: reachFor(bottom))
        } else if !noneBefore {
          updateAnchorForEdge(rows.firstRowIndex, .backward, 0, reach: reachFor(away))
        }
      } else if !noneAfter {
        let away = bottom - last.maxY
        let fromEnd = host.contentHeight - host.scrollOffset
        if ends, fromEnd < away {
          setAnchor(
            .backward(index: effectiveEstimatedTotal, startRow: nil), reach: reachFor(fromEnd))
        } else {
          updateAnchorForEdge(
            rows.firstRowIndex + rows.rowsLength - 1, .forward, 1, reach: reachFor(away))
        }
      }
      return
    }

    if rows.atStart && rows.firstRowIndex != 0 {
      setAnchor(.top)
      return
    }

    // A page must hold what's on screen with room on both sides, or paging
    // flips between its edges.
    let span = visible.last - visible.first + 1
    if pageSize < span + 4 * threshold {
      pageSize = makeEven(span + 4 * threshold)
      version += 1
      return
    }

    // A page that reached the viewport: a page about what's on screen in
    // its place, from the rows it read.
    if reach > 0 {
      if case .backward = paging.anchor {
        updateAnchorForEdge(visible.last + 2 * threshold, .backward, 0)
      } else {
        updateAnchorForEdge(visible.first - 2 * threshold, .forward, 1)
      }
      return
    }

    let fromStart = visible.first - rows.firstRowIndex
    let fromEnd = rows.firstRowIndex + rows.rowsLength - 1 - visible.last
    if !noneBefore && fromStart <= threshold {
      updateAnchorForEdge(visible.last + 2 * threshold, .backward, 0)
      return
    }
    if !noneAfter && fromEnd <= threshold {
      updateAnchorForEdge(visible.first - 2 * threshold, .forward, 1)
    }
  }

  // MARK: - Persistence

  // Where the list is, as a restore puts it back: the page from the first
  // row on screen, and how far the viewport is into it, counted from the
  // list's start as if the rows above stood at the estimate (`land` lines
  // it up against the page's first row). The page starts at the row on
  // screen: rows above it stand at heights measured or estimated as they
  // came, and a restore, measuring every row of its page, wouldn't find
  // them so. Stuck to the bottom of a list that follows it, the bottom:
  // the page before the end, whatever has come there by then, scrolled as
  // far as it goes.
  private func position(_ host: any VirtualHost) -> (state: PersistState, offset: Double) {
    let total = effectiveEstimatedTotal
    if options.stickToBottom, stuck {
      return (
        PersistState(
          anchor: .backward(index: total, startRow: nil), estimatedTotal: total,
          hasReachedStart: paging.hasReachedStart, hasReachedEnd: true),
        .greatestFiniteMagnitude
      )
    }
    var anchor = paging.anchor
    let frames = host.rowFrames()
    var first = frames.first
    if let row = frames.first(where: { $0.maxY > host.scrollOffset + 0.5 }) {
      let pageFromIt: Bool
      if case .forward(let index, _) = anchor {
        pageFromIt = index == row.index
      } else {
        pageFromIt = false
      }
      if pageFromIt {
        first = row
      } else if rows.atStart && row.index == rows.firstRowIndex && row.index == 0 {
        anchor = .top
        first = row
      } else if row.index > rows.firstRowIndex, let above = rows.rowAt(row.index - 1) {
        anchor = .forward(index: row.index, startRow: options.toStartRow(above))
        first = row
      }
    }
    let offset = first.map { Double($0.index) * rowEstimate + host.scrollOffset - $0.minY } ?? 0
    return (
      PersistState(
        anchor: anchor, estimatedTotal: total, hasReachedStart: paging.hasReachedStart,
        hasReachedEnd: paging.hasReachedEnd),
      offset
    )
  }

  // Scrolls report every time; updates only when paging changed.
  private func persist(onlyIfChanged: Bool = false) {
    // Nor while a page reaches the viewport: restored, the page would be
    // only a page from far above (or below) it.
    if landing || reach > 0 { return }
    guard let host, isListContextCurrent, let report = options.onScrollStateChange else { return }
    let (next, offset) = position(host)
    if onlyIfChanged && lastPersisted == next { return }
    lastPersisted = next
    let state = ScrollState(
      anchor: next.anchor, scrollOffset: offset, estimatedTotal: next.estimatedTotal,
      hasReachedStart: next.hasReachedStart, hasReachedEnd: next.hasReachedEnd,
      listContext: options.listContext)
    lastWritten = state
    report(state)
  }
}

private func boundIndex(_ target: Int, _ first: Int, _ length: Int) -> Int {
  if length == 0 { return first }
  return max(first, min(first + length - 1, target))
}

// The most pages a page reaching a viewport far into the space reads at
// once. Farther, it goes as far as that, and on from there.
private let maxReachPages = 10

private func nearPageEdgeThreshold(_ pageSize: Int) -> Int {
  (pageSize + 9) / 10
}

private func makeEven(_ n: Int) -> Int { n % 2 == 0 ? n : n + 1 }
