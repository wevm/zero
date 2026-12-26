/// `LIKE` and `ILIKE` (`packages/zql/src/builder/like.ts`).
///
/// JS compiles a pattern without wildcards to a string comparison, and
/// anything else to a `RegExp` with the `s` and `u` flags, so `_` matches one
/// code point. `ILIKE` lowercases both the pattern and the input with
/// `toLowerCase()`, as the replica's `lower()` does, and then matches them
/// as `LIKE` does.
package struct LikePattern: Sendable {
  package struct InvalidPattern: Error, CustomStringConvertible {
    package let description: String
  }

  enum Token: Sendable, Equatable {
    case any  // %
    case one  // _
    case scalar(Unicode.Scalar)
  }

  enum Matcher: Sendable {
    case exact(String)
    case wildcard([Token])
  }

  let matcher: Matcher
  let caseInsensitive: Bool

  package init(_ pattern: String, caseInsensitive: Bool) throws(InvalidPattern) {
    self.caseInsensitive = caseInsensitive
    let pattern = caseInsensitive ? JSCase.lowercase(pattern) : pattern
    let scalars = Array(pattern.unicodeScalars)
    if !scalars.contains(where: { $0 == "_" || $0 == "%" || $0 == "\\" }) {
      matcher = .exact(pattern)
      return
    }
    var tokens: [Token] = []
    var i = 0
    while i < scalars.count {
      switch scalars[i] {
      case "%": tokens.append(.any)
      case "_": tokens.append(.one)
      case "\\":
        if i == scalars.count - 1 {
          throw InvalidPattern(description: "LIKE pattern must not end with escape character")
        }
        i += 1
        tokens.append(.scalar(scalars[i]))
      case let c:
        tokens.append(.scalar(c))
      }
      i += 1
    }
    matcher = .wildcard(tokens)
  }

  package func matches(_ input: String) -> Bool {
    let input = caseInsensitive ? JSCase.lowercase(input) : input
    switch matcher {
    case .exact(let p):
      // Code unit equality: Swift's `==` would equate canonically
      // equivalent strings, which JS does not.
      return input.utf16.elementsEqual(p.utf16)
    case .wildcard(let tokens):
      return Self.match(tokens, Array(input.unicodeScalars))
    }
  }

  /// Full-string wildcard match with backtracking to the last `%`.
  static func match(_ p: [Token], _ s: [Unicode.Scalar]) -> Bool {
    var pi = 0
    var si = 0
    var starP = -1
    var starS = 0
    while si < s.count {
      if pi < p.count {
        switch p[pi] {
        case .any:
          starP = pi
          starS = si
          pi += 1
          continue
        case .one:
          pi += 1
          si += 1
          continue
        case .scalar(let c) where c == s[si]:
          pi += 1
          si += 1
          continue
        default:
          break
        }
      }
      if starP >= 0 {
        pi = starP + 1
        starS += 1
        si = starS
        continue
      }
      return false
    }
    while pi < p.count, p[pi] == .any { pi += 1 }
    return pi == p.count
  }
}

/// JS case mapping.
enum JSCase {
  /// `String.prototype.toLowerCase`: full Unicode lowercase mapping, with
  /// the context-dependent final sigma.
  static func lowercase(_ s: String) -> String {
    let scalars = Array(s.unicodeScalars)
    var out = String.UnicodeScalarView()
    for (i, scalar) in scalars.enumerated() {
      if scalar == "\u{03A3}" {
        out.append(isFinalSigma(scalars, i) ? "\u{03C2}" : "\u{03C3}")
        continue
      }
      out.append(contentsOf: scalar.properties.lowercaseMapping.unicodeScalars)
    }
    return String(out)
  }

  /// Unicode's Final_Sigma condition: preceded by a cased letter (skipping
  /// case-ignorable characters) and not followed by one.
  static func isFinalSigma(_ scalars: [Unicode.Scalar], _ i: Int) -> Bool {
    var before = false
    var j = i - 1
    while j >= 0 {
      let p = scalars[j].properties
      if p.isCaseIgnorable { j -= 1; continue }
      before = p.isCased
      break
    }
    if !before { return false }
    j = i + 1
    while j < scalars.count {
      let p = scalars[j].properties
      if p.isCaseIgnorable { j += 1; continue }
      return !p.isCased
    }
    return true
  }
}

/// Escapes the wildcards of `value` (`%` and `_`) for a `LIKE` pattern, as
/// in `.where { $0.title.ilike("%\(escapeLike(text))%") }`
/// (`packages/zql/src/query/escape-like.ts`).
public func escapeLike(_ value: String) -> String {
  var out = ""
  for c in value.unicodeScalars {
    if c == "%" || c == "_" { out.unicodeScalars.append("\\") }
    out.unicodeScalars.append(c)
  }
  return out
}
