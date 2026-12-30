//! The compile report (test-suite/rules/formats.md, Appendix B): what a schema costs to
//! load and its rules to check, for comparing two implementations. It reads
//! the numbers off the schema: nothing is counted again for it.

use crate::Result;
use crate::resolve::Schema;
use crate::rulelang::{Use, path};

impl Schema {
    /// The lines of the compile report, sorted: the load cost, each type
    /// definition's entries and the operations of its rule, the steps for
    /// each character of the arguments that rules read, and each use of a pattern.
    ///
    /// ```
    /// let schema = haus_schema::Schema::parse(haus_schema::std_module("std/uuid").unwrap()).unwrap();
    /// assert_eq!(schema.report(), [
    ///     "argument ./schema#Uuid Uuid $[0] 2",
    ///     "cost 5408 52 3744",
    ///     "type ./schema#Uuid 3 1",
    ///     "use ./schema#Uuid 0 46 36 68 1",
    /// ]);
    /// ```
    pub fn report(&self) -> Vec<String> {
        let costs = &self.costs;
        let mut out = vec![format!("cost {} {} {}", costs.schema.total(), costs.schema.entries, costs.schema.pairs)];
        // Both in the order of the definitions of a file; a file's are together.
        let operations: std::collections::HashMap<&str, u64> =
            costs.rules.iter().map(|(id, c)| (&**id, c.operations)).collect();
        for (id, entries) in &costs.definitions {
            out.push(format!("type {id} {entries} {}", operations.get(&**id).unwrap_or(&0)));
        }
        for (id, c) in &costs.rules {
            out.extend(c.tag.map(|steps| format!("argument {id} - - {steps}")));
            out.extend(c.arguments.iter().map(|a| format!("argument {id} {} {} {}", a.case, path(&a.path), a.steps)));
            out.extend(c.uses.iter().enumerate().map(|(k, u)| line(id, k, u)));
        }
        out.extend(costs.patterns.iter().map(|(id, u)| line(id, 0, u)));
        out.sort_unstable();
        out
    }
}

/// The compile report of a schema that was loaded, or `error CODE` of one that wasn't.
pub fn compile_report(schema: &Result<Schema>) -> Vec<String> {
    match schema {
        Ok(schema) => schema.report(),
        Err(e) => vec![format!("error {}", e.code().map_or("none", |c| c.as_str()))],
    }
}

fn line(id: &str, k: usize, Use { nodes, positions, runs, width }: &Use) -> String {
    format!("use {id} {k} {nodes} {positions} {runs} {width}")
}
