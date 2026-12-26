import Synchronization
import Testing
import ZeroTesting

@testable import Zero

/// Edges of the connection the client scenarios can't express: log levels,
/// the `maxHeaderLength` boundary, and a transport that calls back from
/// inside `send`. Expected values follow `packages/zero-client/src/client/zero.ts`.
@Suite @MainActor struct HardenConnectionTests {
  static let create = defineMutator("issue.create") { (tx, id: String) in
    try tx.mutate.issue.insert(
      Issue(id: id, title: "", description: "", closed: false, createdAt: 1))
  }

  let scheduler = ManualScheduler(now: 1_700_000_000_000)
  let log = RecordingLogSink()

  func makeZero(
    _ sockets: any SocketFactory, maxHeaderLength: Int? = nil, auth: String? = nil,
    logLevel: LogLevel = .warn
  ) throws -> Zero<Void> {
    var options = ZeroOptions(
      cacheURL: "http://zero.test", userID: "u", storageKey: randomID(), storage: .memory)
    options.logSink = log
    options.logLevel = logLevel
    options.auth = auth
    options.onClientStateNotFound = {}
    options.onUpdateNeeded = { _ in }
    if let maxHeaderLength { options.maxHeaderLength = maxHeaderLength }
    return try Zero(
      schema: .test, mutators: [Self.create], options: options, scheduler: scheduler,
      socketFactory: sockets)
  }

  func connect(_ sockets: MockSocketFactory) throws -> MockSocket {
    scheduler.runDueTimers()
    let socket = try #require(sockets.sockets.last)
    socket.receive(text: #"["connected",{"wsid":"w"}]"#)
    scheduler.runDueTimers()
    return socket
  }

  func levels(startingWith prefix: String) -> [LogLevel] {
    log.entries.filter { $0.message.hasPrefix(prefix) }.map(\.level)
  }

  // MARK: - Log levels (075b4215e, 79adc09fb, 42316d521)

  /// A connection's life, as zero-client logs it: each message, at its level, in order.
  @Test func logsTheConnectionsLifeAsZeroClientDoes() throws {
    let sockets = MockSocketFactory()
    let zero = try makeZero(sockets, logLevel: .debug)
    scheduler.runDueTimers()
    let socket = try #require(sockets.sockets.last)
    socket.open()
    socket.receive(text: #"["connected",{"wsid":"w"}]"#)
    scheduler.runDueTimers()
    // No traffic: a ping, which the server doesn't answer.
    scheduler.advance(by: 5_000)
    scheduler.advance(by: 5_000)
    zero.close()
    zero.close()
    let expected: [(LogLevel, String)] = [
      (.info, "Connecting..."), (.info, "Connecting to ws://zero.test/"),
      (.debug, "Waiting for connection to be acknowledged"),
      (.info, "Got socket open event: timeToOpenMs="), (.info, "Connected: timeToConnectMs="),
      (.info, "ping failed in 5000 ms - disconnecting"),
      (.info, "disconnecting: reason=PingTimeout connectionState=connected"),
      (.debug, "Closing Zero instance"), (.info, "disconnecting: reason=ClientClosed"),
      (.debug, "close() called on already closed instance"),
    ]
    var rest = log.entries[...]
    for (level, prefix) in expected {
      let i = try #require(
        rest.firstIndex { $0.message.hasPrefix(prefix) }, "no \"\(prefix)\" after the last")
      #expect(rest[i].level == level, "\(prefix)")
      rest = rest[(i + 1)...]
    }
  }

  /// 075b4215e: a ClientNotFound while connecting is logged at warn, both
  /// the error message and the connect failure, and nothing is logged as an
  /// error.
  @Test func clientNotFoundIsLoggedAtWarn() throws {
    let sockets = MockSocketFactory()
    let zero = try makeZero(sockets)
    scheduler.runDueTimers()
    try #require(sockets.sockets.last).receive(
      text: #"["error",{"kind":"ClientNotFound","message":"m","origin":"zeroCache"}]"#)
    scheduler.runDueTimers()
    #expect(levels(startingWith: "ClientNotFound:\n\n") == [.warn])
    #expect(levels(startingWith: "Failed to connect") == [.warn])
    #expect(log.entries.filter { $0.level == .error } == [])
    zero.close()
  }

  /// 27a55bbfc: another client's GC collected this client while it was away,
  /// so its next connect fails with ClientNotFound, logged at warn, and it
  /// recovers through onClientStateNotFound. Its client ID in another
  /// client group's deleted clients is not about it.
  @Test(arguments: [true, false])
  func aClientCollectedByAnotherClientReloadsOnConnect(ownGroup: Bool) throws {
    let sockets = MockSocketFactory()
    let zero = try makeZero(sockets)
    var notFound = 0
    zero.engine.onClientStateNotFound = { notFound += 1 }
    let socket = try connect(sockets)
    let engine = zero.engine
    engine.database.apply([
      .setDeletedClients([
        ClientIDPair(
          clientGroupID: ownGroup ? engine.clientGroupID : "other-cg", clientID: engine.clientID)
      ])
    ])
    socket.serverClose(code: 1006)
    scheduler.runDueTimers()
    if ownGroup {
      #expect(sockets.sockets.count == 1)
      #expect(notFound == 1)
      #expect(
        zero.connection.state
          == .error(reason: "Client \(engine.clientID) was garbage collected by another client"))
      #expect(levels(startingWith: "Failed to connect") == [.warn])
      #expect(log.entries.filter { $0.level == .error } == [])
    } else {
      #expect(sockets.sockets.count == 2)
      #expect(notFound == 0)
      #expect(zero.connection.state.status == .connecting)
    }
    zero.close()
  }

  /// 79adc09fb: an auth error while connected (including a push or
  /// transform the API server answered with 401 or 403) is logged at warn,
  /// and nothing is logged as an error.
  @Test(arguments: [
    #"{"kind":"Unauthorized","message":"m","origin":"zeroCache"}"#,
    #"{"kind":"AuthInvalidated","message":"m","origin":"zeroCache"}"#,
    #"{"kind":"PushFailed","message":"m","origin":"zeroCache","reason":"http","status":401,"mutationIDs":[]}"#,
    #"{"kind":"TransformFailed","message":"m","origin":"zeroCache","reason":"http","status":403,"queryIDs":["q"]}"#,
  ])
  func authErrorsAreLoggedAtWarn(_ body: String) throws {
    let sockets = MockSocketFactory()
    let zero = try makeZero(sockets, auth: "t1")
    let socket = try connect(sockets)
    socket.receive(text: #"["error",\#(body)]"#)
    scheduler.runDueTimers()
    #expect(zero.connection.state.status == .needsAuth)
    let kind = try #require(try JSONParser.parse(Array(body.utf8))["kind"]?.stringValue)
    #expect(levels(startingWith: "\(kind):\n\n") == [.warn])
    #expect(log.entries.filter { $0.level == .error } == [])
    zero.close()
  }

  /// 075b4215e: an error the client can't recover from keeps the error
  /// level, for the message and the connect failure.
  @Test func versionNotSupportedIsLoggedAtError() throws {
    let sockets = MockSocketFactory()
    let zero = try makeZero(sockets)
    scheduler.runDueTimers()
    try #require(sockets.sockets.last).receive(
      text: #"["error",{"kind":"VersionNotSupported","message":"m","origin":"zeroCache"}]"#)
    scheduler.runDueTimers()
    #expect(levels(startingWith: "VersionNotSupported:\n\n") == [.error])
    #expect(levels(startingWith: "Failed to connect") == [.error])
    zero.close()
  }

  // MARK: - maxHeaderLength

  /// `createSocket` moves `initConnection` out of the header only when the
  /// encoded protocol is longer than `maxHeaderLength` (`>`), so a header
  /// of exactly that length still carries it.
  @Test func initConnectionAtExactlyMaxHeaderLengthStaysInTheHeader() throws {
    let probe = MockSocketFactory()
    let first = try makeZero(probe, maxHeaderLength: 1_000_000)
    scheduler.runDueTimers()
    let length = try #require(probe.sockets.last?.secProtocol).utf8.count
    first.close()

    for (maxHeaderLength, inHeader) in [(length, true), (length - 1, false)] {
      let sockets = MockSocketFactory()
      let zero = try makeZero(sockets, maxHeaderLength: maxHeaderLength)
      scheduler.runDueTimers()
      let socket = try #require(sockets.sockets.last)
      let decoded = try SecProtocols.decode(socket.secProtocol ?? "")
      #expect((decoded["initConnectionMessage"] != nil) == inHeader, "\(maxHeaderLength)")
      socket.receive(text: #"["connected",{"wsid":"w"}]"#)
      scheduler.runDueTimers()
      let sentInit = socket.messages.contains { $0.hasPrefix(#"["initConnection""#) }
      #expect(sentInit == !inHeader, "\(maxHeaderLength)")
      zero.close()
    }
  }

  // MARK: - A transport that calls back from inside send

  /// Delivers what `reply` returns for a sent frame before `send` returns.
  final class EagerSocketFactory: SocketFactory {
    let mock = MockSocketFactory()
    var reply: (String, MockSocket) -> Void = { _, _ in }

    final class Connection: SocketConnection {
      let socket: MockSocket
      let factory: EagerSocketFactory
      init(_ socket: MockSocket, _ factory: EagerSocketFactory) {
        self.socket = socket
        self.factory = factory
      }
      func send(_ text: String) {
        socket.send(text)
        factory.reply(text, socket)
      }
      func close(code: Int?) { socket.close(code: code) }
    }

    func open(
      url: String, secProtocol: String?, events: any SocketEvents
    )
      -> any SocketConnection
    {
      _ = mock.open(url: url, secProtocol: secProtocol, events: events)
      return Connection(mock.sockets.last!, self)
    }
  }

  /// A pong delivered from inside the ping's `send` still counts: the
  /// client stays connected on the same socket.
  @Test(.timeLimit(.minutes(1)))
  func pongFromInsideThePingSend() throws {
    let factory = EagerSocketFactory()
    let zero = try makeZero(factory)
    let socket = try connect(factory.mock)
    factory.reply = { text, socket in
      if text.hasPrefix(#"["ping""#) { socket.receive(text: #"["pong",{}]"#) }
    }
    for _ in 0..<3 { scheduler.advance(by: 5000) }
    #expect(zero.connection.state == .connected)
    #expect(factory.mock.sockets.count == 1)
    #expect(socket.messages.filter { $0.hasPrefix(#"["ping""#) }.count == 3)
    zero.close()
  }

  /// The socket drops from inside the push's `send`: the client
  /// reconnects and pushes the mutation again on the new socket.
  @Test(.timeLimit(.minutes(1)))
  func closeFromInsideThePushSend() throws {
    let factory = EagerSocketFactory()
    let zero = try makeZero(factory)
    let first = try connect(factory.mock)
    factory.reply = { text, socket in
      if text.hasPrefix(#"["push""#), socket === first { socket.serverClose(code: 1006) }
    }
    zero.mutate(Self.create("a"))
    scheduler.runDueTimers()
    #expect(factory.mock.sockets.count == 2)
    let second = try connect(factory.mock)
    #expect(zero.connection.state == .connected)
    #expect(second.messages.filter { $0.hasPrefix(#"["push""#) }.count == 1)
    zero.close()
  }

  /// An auth error delivered from inside the `send` of the handshake's
  /// `changeDesiredQueries`: the error wins, and the client waits in
  /// needs-auth with no socket instead of reporting connected.
  @Test(.timeLimit(.minutes(1)))
  func authErrorFromInsideTheHandshakeSend() throws {
    let factory = EagerSocketFactory()
    let zero = try makeZero(factory)
    let all = defineQuery("issues.all") { () in zql.issue.orderBy(\.id, .asc) }
    scheduler.runDueTimers()
    let view = try zero.materialize(all())
    factory.reply = { text, socket in
      if text.hasPrefix(#"["changeDesiredQueries""#) {
        socket.receive(
          text: #"["error",{"kind":"Unauthorized","message":"no","origin":"zeroCache"}]"#)
      }
    }
    let socket = try #require(factory.mock.sockets.last)
    socket.receive(text: #"["connected",{"wsid":"w"}]"#)
    scheduler.runDueTimers()
    #expect(socket.closed)
    #expect(zero.connection.state.status == .needsAuth)
    scheduler.advance(by: 20_000)
    #expect(zero.connection.state.status == .needsAuth)
    #expect(factory.mock.sockets.count == 1)
    view.destroy()
    zero.close()
  }

  // MARK: - Auth

  func authToken(_ socket: MockSocket?) throws -> String? {
    try SecProtocols.decode(#require(socket?.secProtocol))["authToken"]?.stringValue
  }

  /// The client that replaces one the server lost (`replaceClient`, the default `onClientStateNotFound`) connects with the token the app last gave through `connect(_:)`, not the one in the options: the old token may be the expired one.
  @Test func aReplacedClientKeepsTheRotatedToken() throws {
    let sockets = MockSocketFactory()
    var options = ZeroOptions(
      cacheURL: "http://zero.test", userID: "u", auth: "t1", storageKey: randomID(),
      storage: .memory)
    options.logSink = log
    let zero = try Zero(
      schema: .test, mutators: [Self.create], options: options, scheduler: scheduler,
      socketFactory: sockets)
    let first = try connect(sockets)
    try zero.connection.connect(.set("t2"))
    scheduler.runDueTimers()
    #expect(first.messages.contains(#"["updateAuth",{"auth":"t2"}]"#))
    first.receive(
      text: #"["error",{"kind":"ClientNotFound","message":"gone","origin":"zeroCache"}]"#)
    scheduler.runDueTimers()
    #expect(sockets.sockets.count == 2)
    #expect(try authToken(sockets.sockets.last) == "t2")
    zero.close()
  }

  /// A logged-out client can't take a token: JS's `#setAuth` throws `checkAuthValid`'s error, so `connect({auth})` rejects before it does anything. Connected, the server gets no `updateAuth`; in needs-auth, the client stays there and never sends the token. `auth: null` clears the token: no `updateAuth`, and the next connection carries none.
  @Test func connectWithAuthOnALoggedOutClientThrowsAndClearDropsTheToken() throws {
    let sockets = MockSocketFactory()
    var options = ZeroOptions(
      cacheURL: "http://zero.test", storageKey: randomID(), storage: .memory)
    options.logSink = log
    let zero = try Zero(
      schema: .test, mutators: [Self.create], options: options, scheduler: scheduler,
      socketFactory: sockets)
    let first = try connect(sockets)
    let rejection = ConnectionError.client(
      .internal, message: "ZeroOptions.userID is required when auth is set.")
    #expect(throws: rejection) { try zero.connection.connect(.set("t")) }
    scheduler.runDueTimers()
    #expect(!first.messages.contains { $0.hasPrefix(#"["updateAuth""#) })
    first.receive(
      text: #"["error",{"kind":"Unauthorized","message":"no","origin":"zeroCache"}]"#)
    scheduler.runDueTimers()
    #expect(zero.connection.state.status == .needsAuth)
    #expect(throws: rejection) { try zero.connection.connect(.set("t")) }
    scheduler.runDueTimers()
    #expect(sockets.sockets.count == 1)
    #expect(zero.connection.state.status == .needsAuth)
    // An empty token is no token, so it still resumes.
    try zero.connection.connect(.set(""))
    scheduler.runDueTimers()
    #expect(sockets.sockets.count == 2)
    #expect(try authToken(sockets.sockets.last) == nil)
    zero.close()

    let signedIn = MockSocketFactory()
    let other = try makeZero(signedIn, auth: "t1")
    let socket = try connect(signedIn)
    #expect(try authToken(socket) == "t1")
    try other.connection.connect(.set("t2"))
    try other.connection.connect(.clear)
    scheduler.runDueTimers()
    #expect(
      socket.messages.filter { $0.hasPrefix(#"["updateAuth""#) } == [
        #"["updateAuth",{"auth":"t2"}]"#
      ])
    socket.receive(
      text: #"["error",{"kind":"Unauthorized","message":"no","origin":"zeroCache"}]"#)
    scheduler.runDueTimers()
    #expect(other.connection.state.status == .needsAuth)
    try other.connection.connect()
    scheduler.runDueTimers()
    #expect(signedIn.sockets.count == 2)
    #expect(try authToken(signedIn.sockets.last) == nil)
    other.close()
  }

  // MARK: - A message cut off by the connection's end

  /// A socket the test feeds. `PartialFrameSocket` is one that can deliver part of a frame, as URLSession's does.
  /// One reader at a time: `receive` is called by a single task.
  class ScriptSocket: Socket, @unchecked Sendable {
    let feed: AsyncThrowingStream<SocketMessage, any Error>.Continuation
    private var messages: AsyncThrowingStream<SocketMessage, any Error>.AsyncIterator
    init() {
      let (stream, feed) = AsyncThrowingStream<SocketMessage, any Error>.makeStream()
      self.feed = feed
      messages = stream.makeAsyncIterator()
    }
    func send(_ message: SocketMessage) async throws {}
    func receive() async throws -> SocketMessage? { try await messages.next() }
    func close(code: Int, reason: String) async { feed.finish() }
  }
  final class PartialFrameSocket: ScriptSocket, DeliversPartialFrames, @unchecked Sendable {
    private let pings = Mutex<[CheckedContinuation<Void, any Error>]>([])
    func ping() async throws {
      try await withCheckedThrowingContinuation { c in pings.withLock { $0.append(c) } }
    }
    /// Answers the pings waiting: with a pong, or with `error`, as when the connection has ended.
    func answerPings(_ error: (any Error)? = nil) {
      let waiting = pings.withLock { p in
        defer { p = [] }
        return p
      }
      for c in waiting {
        if let error { c.resume(throwing: error) } else { c.resume() }
      }
    }
  }

  final class ScriptTransport: Transport, Sendable {
    let partialFrames: Bool
    let sockets = Mutex<[ScriptSocket]>([])
    init(partialFrames: Bool) { self.partialFrames = partialFrames }
    func connect(url: String, secProtocol: String?) async throws -> any Socket {
      let socket = partialFrames ? PartialFrameSocket() : ScriptSocket()
      sockets.withLock { $0.append(socket) }
      return socket
    }
    var count: Int { sockets.withLock { $0.count } }
    var last: ScriptSocket? { sockets.withLock { $0.last } }
  }

  final class StatusLog { var all: [ConnectionStatus] = [] }

  /// Lets the socket tasks run, and fires the timers due, until `done`.
  func settle(until done: () -> Bool) async {
    for _ in 0..<200 where !done() {
      await Task.yield()
      scheduler.runDueTimers()
    }
  }

  /// A cut-off `pokePart`: what URLSession returns when the connection ends partway through the frame.
  static let cutMessage = #"["pokePart",{"pokeID":"p1","rowsPatch":[{"op":"put","tableName":"is"#

  /// Opens a client on `transport` and waits for it to connect, then sends `cutMessage`.
  func connectAndSendCutMessage(
    _ transport: ScriptTransport
  ) async throws -> (Zero<Void>, StatusLog) {
    let zero = try makeZero(TransportSocketFactory(transport))
    let states = StatusLog()
    _ = zero.connection.subscribe { states.all.append($0.status) }
    await settle { transport.count == 1 }
    let socket = try #require(transport.last)
    socket.feed.yield(.text(#"["connected",{"wsid":"w1"}]"#))
    await settle { zero.connection.state.status == .connected }
    try #require(zero.connection.state.status == .connected)
    socket.feed.yield(.text(Self.cutMessage))
    await settle { false }
    return (zero, states)
  }

  /// URLSession returns the part of a frame it has when the connection ends partway through it; a browser drops the part and reports 1006, and JS reconnects. Here the client does too, rather than stopping in `.error` on the part.
  @Test func aMessageCutOffByTheConnectionsEndReconnects() async throws {
    let transport = ScriptTransport(partialFrames: true)
    let (zero, states) = try await connectAndSendCutMessage(transport)
    #expect(zero.connection.state.status == .connected, "the error waits for the connection")
    let first = try #require(transport.last as? PartialFrameSocket)
    first.feed.finish(throwing: SocketClosed(code: 1006, reason: "reset", wasClean: false))
    await settle { transport.count == 2 }
    scheduler.advance(by: 5000)
    await settle { transport.count == 2 }
    try #require(transport.count == 2)
    transport.last?.feed.yield(.text(#"["connected",{"wsid":"w2"}]"#))
    await settle { zero.connection.state.status == .connected }
    #expect(zero.connection.state.status == .connected)
    #expect(!states.all.contains(.error))
    // The ping failing after the close changes nothing.
    first.answerPings(SocketClosed(code: 1006, reason: "reset", wasClean: false))
    await settle { false }
    #expect(zero.connection.state.status == .connected)
    zero.close()
  }

  /// URLSession can report the connection's end seconds after the part of the frame, on a busy device: the ping that fails tells the client the message was cut off, however late the close comes.
  @Test func aCutMessageReconnectsWhenItsPingFailsBeforeTheCloseComes() async throws {
    let transport = ScriptTransport(partialFrames: true)
    let (zero, states) = try await connectAndSendCutMessage(transport)
    let socket = try #require(transport.last as? PartialFrameSocket)
    scheduler.advance(by: 5000)
    await settle { false }
    #expect(zero.connection.state.status == .connected, "no close yet, and the ping not answered")
    socket.answerPings(SocketClosed(code: 1006, reason: "Socket is not connected", wasClean: false))
    await settle { transport.count == 2 }
    try #require(transport.count == 2)
    transport.last?.feed.yield(.text(#"["connected",{"wsid":"w2"}]"#))
    await settle { zero.connection.state.status == .connected }
    #expect(zero.connection.state.status == .connected)
    #expect(!states.all.contains(.error))
    zero.close()
  }

  /// A message that doesn't make sense on a socket that answers a ping is the server's error, as in JS.
  @Test func aBadMessageOnASocketThatAnswersAPingIsAnError() async throws {
    let transport = ScriptTransport(partialFrames: true)
    let (zero, _) = try await connectAndSendCutMessage(transport)
    #expect(zero.connection.state.status == .connected)
    try #require(transport.last as? PartialFrameSocket).answerPings()
    await settle { zero.connection.state.status == .error }
    #expect(zero.connection.state.status == .error)
    #expect(transport.count == 1)
    zero.close()
  }

  /// A server that never answers the ping, on a socket that stays open: the error stands once the grace period is over.
  @Test func aBadMessageOnASocketThatStaysOpenIsAnError() async throws {
    let transport = ScriptTransport(partialFrames: true)
    let (zero, _) = try await connectAndSendCutMessage(transport)
    scheduler.advance(by: Engine.partialFrameGraceMs - 1)
    await settle { false }
    #expect(zero.connection.state.status == .connected)
    scheduler.advance(by: 1)
    await settle { zero.connection.state.status == .error }
    #expect(zero.connection.state.status == .error)
    #expect(transport.count == 1)
    (transport.last as? PartialFrameSocket)?.answerPings()
    zero.close()
  }

  /// A close frame after the message means it arrived whole: its error stands.
  @Test func aBadMessageBeforeACleanCloseIsAnError() async throws {
    let transport = ScriptTransport(partialFrames: true)
    let (zero, _) = try await connectAndSendCutMessage(transport)
    transport.last?.feed.finish()
    await settle { zero.connection.state.status == .error }
    #expect(zero.connection.state.status == .error)
    (transport.last as? PartialFrameSocket)?.answerPings(
      SocketClosed(code: 1000, reason: "", wasClean: true))
    zero.close()
  }

  /// A socket that never delivers part of a frame, like a browser's, gets JS's behavior: the error at once.
  @Test func aBadMessageFromAWholeFrameSocketIsAnErrorAtOnce() async throws {
    let transport = ScriptTransport(partialFrames: false)
    let (zero, _) = try await connectAndSendCutMessage(transport)
    #expect(zero.connection.state.status == .error)
    zero.close()
  }

  /// 06622e6ec: the nth consecutive transport failure waits between half
  /// of 500 ms × 2^(n−1) and all of it, until that reaches the 5 s interval.
  /// Rows follow `reconnect-backoff.test.ts`.
  @Test(arguments: [
    (1, 250.0, 500.0), (2, 500, 1000), (3, 1000, 2000), (4, 2000, 4000), (5, 5000, 5000),
    (50, 5000, 5000),
  ])
  func transportFailureBackoff(failures: Int, min: Double, max: Double) {
    #expect(reconnectBackoffMs(failures, maxMs: 5_000) { 0 } == min)
    #expect(reconnectBackoffMs(failures, maxMs: 5_000) { 0.999999 } == max)
  }
}
