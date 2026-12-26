//! AST normalization (`normalizeAST` in `packages/zero-protocol/src/ast.ts`):
//! `related` sorted by alias, `where` flattened. Two ASTs that describe the
//! same query, with their conditions listed in the same order, hash the same
//! once normalized.
//!
//! [`crate::sort`] reproduces V8's sort, since the order of `related` decides
//! the hash.

use super::*;
use crate::sort;
use crate::strings::utf8;
use std::cmp::Ordering;

impl Ast {
    pub fn normalized(&self) -> Ast {
        let mut ast = self.clone();
        ast.where_ = self
            .where_
            .as_ref()
            .map(|w| normalize_condition(&normalize_subqueries(w)));
        if let Some(related) = &self.related {
            let mut related: Vec<CorrelatedSubquery> = related
                .iter()
                .map(|r| {
                    let mut r = r.clone();
                    r.subquery = Box::new(r.subquery.normalized());
                    r
                })
                .collect();
            if related
                .windows(2)
                .any(|w| cmp_related(&w[0], &w[1]).is_gt())
            {
                sort::sort(&mut related, cmp_related);
            }
            ast.related = Some(related);
        }
        ast
    }
}

fn normalize_subqueries(cond: &Condition) -> Condition {
    match cond {
        Condition::Simple { .. } => cond.clone(),
        Condition::CorrelatedSubquery {
            related,
            op,
            flip,
            scalar,
        } => {
            let mut related = related.clone();
            related.subquery = Box::new(related.subquery.normalized());
            Condition::CorrelatedSubquery {
                related,
                op: *op,
                flip: *flip,
                scalar: *scalar,
            }
        }
        Condition::And(c) => Condition::And(c.iter().map(normalize_subqueries).collect()),
        Condition::Or(c) => Condition::Or(c.iter().map(normalize_subqueries).collect()),
    }
}

pub fn normalize_condition(cond: &Condition) -> Condition {
    let (is_and, children) = match cond {
        Condition::And(c) => (true, c),
        Condition::Or(c) => (false, c),
        _ => return cond.clone(),
    };
    let mut conditions = Vec::with_capacity(children.len());
    for c in children {
        match (is_and, normalize_condition(c)) {
            (true, Condition::And(nested)) | (false, Condition::Or(nested)) => {
                conditions.extend(nested)
            }
            (_, n) => conditions.push(n),
        }
    }
    // A singleton conjunction is the condition itself. Empty ones are
    // meaningful: an empty `and` is true and an empty `or` is false.
    if conditions.len() == 1 {
        return conditions.pop().expect("one");
    }
    // Not sorted: the filters test the conditions in this order and stop at
    // the first that decides the result, so the order the query lists them
    // in is the order they run in.
    if is_and {
        Condition::And(conditions)
    } else {
        Condition::Or(conditions)
    }
}

pub(crate) fn cmp_related(a: &CorrelatedSubquery, b: &CorrelatedSubquery) -> Ordering {
    utf8(
        a.subquery.alias.as_deref().unwrap_or(""),
        b.subquery.alias.as_deref().unwrap_or(""),
    )
}
