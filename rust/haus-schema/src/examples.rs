//! A rule's examples, run (spec/rules.md §10), as tools run them (`haus
//! check`, `haus package check`, editors): a compile checks them against
//! the type's shape only (§4.4), and never runs them.

use crate::locate::positions;
use crate::resolve::Schema;
use crate::rulelang::syntax::Example;
use crate::{Error, syntax};
use haus::ErrorCode as Code;

impl Schema {
    /// The examples of the rules of the schema's own file, run (rules.md
    /// §10): an `ok` example holds when it decodes as its type, with every
    /// rule; a `bad` one when it fails with `rule-rejected` at `$`, the
    /// example itself, for the type's own rule. Each one that doesn't hold
    /// is `rule-example`, at the example, in the order of the file.
    pub fn run_examples(&self) -> Vec<Error> {
        let text = &self.files()[0].text;
        let Ok(file) = syntax::parse(text) else { return vec![] };
        let (places, whys): (Vec<usize>, Vec<String>) = file
            .types
            .iter()
            .filter_map(|def| Some((def.name.as_str(), def.rule.as_deref()?)))
            .flat_map(|(name, rule)| rule.examples.iter().map(move |x| (name, x)))
            .filter_map(|(name, x)| self.example(name, x).err().map(|why| (x.pos, why)))
            .unzip();
        let at = positions(text, &places).into_iter().zip(whys);
        at.map(|((line, column), reason)| syntax::Error { code: Code::RuleExample, reason, line, column }.into())
            .collect()
    }

    /// Whether the example `x` of the rule of the type `name` holds; if not, why.
    fn example(&self, name: &str, x: &Example) -> Result<(), String> {
        let id = self.definition(name).map_or(name, |d| &*d.id);
        let shown = crate::quote(name);
        match (x.ok, self.decode(name, &x.value)) {
            (true, Ok(_)) => Ok(()),
            (true, Err(e)) => Err(format!("the ok example of {shown} doesn't decode as the type: {e}")),
            (false, Ok(_)) => Err(format!("the bad example of {shown} decodes as the type: its rule accepts it")),
            (false, Err(e))
                if e.code == Code::RuleRejected
                    && e.path.is_empty()
                    && e.rejection().is_some_and(|r| r.type_id() == id) =>
            {
                Ok(())
            }
            (false, Err(e)) => {
                Err(format!("the bad example of {shown} fails otherwise than by its rule: {e} ({})", e.code))
            }
        }
    }
}
