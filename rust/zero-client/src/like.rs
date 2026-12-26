//! `LIKE` and `ILIKE` (`packages/zql/src/builder/like.ts`).
//!
//! JS compiles a pattern without wildcards to a string comparison, and
//! anything else to a `RegExp` with the `s` and `u` flags, so `_` matches one
//! code point. `ILIKE` lowercases both the pattern and the input with
//! `toLowerCase()`, as the replica's `lower()` does, and then matches them as
//! `LIKE` does.

use std::fmt;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct InvalidPattern(pub &'static str);

impl fmt::Display for InvalidPattern {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.0)
    }
}

impl std::error::Error for InvalidPattern {}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Token {
    /// `%`
    Any,
    /// `_`
    One,
    Char(char),
}

#[derive(Clone, Debug)]
enum Matcher {
    Exact(String),
    Wildcard(Vec<Token>),
}

/// A compiled `LIKE` or `ILIKE` pattern.
#[derive(Clone, Debug)]
pub struct LikePattern {
    matcher: Matcher,
    case_insensitive: bool,
}

impl LikePattern {
    pub fn new(pattern: &str, case_insensitive: bool) -> Result<Self, InvalidPattern> {
        let pattern = if case_insensitive {
            pattern.to_lowercase()
        } else {
            pattern.to_owned()
        };
        let matcher = if pattern.contains(['_', '%', '\\']) {
            let mut tokens = Vec::with_capacity(pattern.len());
            let mut chars = pattern.chars();
            while let Some(c) = chars.next() {
                tokens.push(match c {
                    '%' => Token::Any,
                    '_' => Token::One,
                    '\\' => Token::Char(chars.next().ok_or(InvalidPattern(
                        "LIKE pattern must not end with escape character",
                    ))?),
                    c => Token::Char(c),
                });
            }
            Matcher::Wildcard(tokens)
        } else {
            Matcher::Exact(pattern)
        };
        Ok(LikePattern {
            matcher,
            case_insensitive,
        })
    }

    pub fn matches(&self, input: &str) -> bool {
        let lowered;
        let input = if self.case_insensitive {
            lowered = input.to_lowercase();
            &lowered
        } else {
            input
        };
        match &self.matcher {
            Matcher::Exact(p) => input == p,
            Matcher::Wildcard(tokens) => wildcard_match(tokens, &input.chars().collect::<Vec<_>>()),
        }
    }
}

/// Full-string wildcard match with backtracking to the last `%`.
fn wildcard_match(p: &[Token], s: &[char]) -> bool {
    let (mut pi, mut si) = (0, 0);
    let mut star: Option<(usize, usize)> = None;
    while si < s.len() {
        match p.get(pi) {
            Some(Token::Any) => {
                star = Some((pi, si));
                pi += 1;
                continue;
            }
            Some(Token::One) => {
                pi += 1;
                si += 1;
                continue;
            }
            Some(Token::Char(c)) if *c == s[si] => {
                pi += 1;
                si += 1;
                continue;
            }
            _ => {}
        }
        let Some((sp, ss)) = star else { return false };
        pi = sp + 1;
        si = ss + 1;
        star = Some((sp, ss + 1));
    }
    p[pi..].iter().all(|t| *t == Token::Any)
}

/// Escapes the wildcards of `value` (`%` and `_`) for a `LIKE` pattern
/// (`packages/zql/src/query/escape-like.ts`).
pub fn escape_like(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    for c in value.chars() {
        if c == '%' || c == '_' {
            out.push('\\');
        }
        out.push(c);
    }
    out
}
