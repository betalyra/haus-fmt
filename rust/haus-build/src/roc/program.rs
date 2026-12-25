//! The compiled rules of a schema file as a generated Roc module carries
//! them: the bytes of [`Program::to_bytes`], which the Roc package's rule
//! engine reads (`haus.Rules`, `Rules.load`).

use crate::{Error, Result};
use haus::rules::Program;

/// The most bytes of a file's rules: a module has them in hex, in one string.
const MAX_BYTES: usize = 1 << 24;

/// `program` as bytes for `Rules.load`.
pub(super) fn bytes(program: &Program) -> Result<Vec<u8>> {
    let bytes = program.to_bytes();
    match bytes.len() {
        n if n > MAX_BYTES => Err(Error::config(format!(
            "the generated code would be too large: the rules of this file take {n} bytes, \
             and haus-gen roc writes at most {MAX_BYTES}"
        ))),
        _ => Ok(bytes),
    }
}

/// How many levels of a value the rule of the type at `index` reads: one for
/// the arguments of the value's tag, and one more for each binder in a binder.
pub(super) fn levels(program: &Program, index: u32) -> u32 {
    let cases = program.types().get(index as usize).map_or(&[][..], |rule| &rule.cases);
    let depth = cases.iter().map(|case| {
        let mut depths = vec![0];
        for nested in &case.nested {
            depths.push(depths[nested.of as usize] + 1);
        }
        depths.into_iter().max().unwrap_or(0)
    });
    1 + depth.max().unwrap_or(0)
}
