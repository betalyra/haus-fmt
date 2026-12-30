//! One schema file's rules alone, as the batch format of the differential
//! runners reads them (test-suite/rules/formats.md, Appendix A): a file is loaded as any
//! schema is, but for what a runner leaves out of core §14. Its imports are
//! read for their syntax only, and an error of core §14 in its types is only
//! what `=TYPE` lines give; a type that doesn't resolve is left out, and one
//! with a rule that reaches it, or that is defined twice, is `rule-invalid`.
//!
//! A schema binding loads rules with its schemas instead ([`crate::Schema`]).

use crate::graph::Unresolved;
use crate::resolve::{Schema, compile_alone};
use crate::syntax;
use haus::{ErrorCode as Code, Value};

/// A file's rules, loaded.
#[derive(Debug, Clone)]
pub struct BatchRules {
    schema: Schema,
    /// The first error of core §14 in the file, which `=TYPE` lines give.
    wrong: Option<Code>,
}

/// The codes a batch runner reports for a file that can't be read, others
/// being `schema-syntax`: a number of the rule language over 1000 characters
/// is `number-too-long` (§3.2), nesting over 128 levels `rule-too-large` (§7.6).
const READ_CODES: [Code; 4] = [Code::NumberTooLong, Code::RuleTooLarge, Code::TypeTooDeep, Code::VersionDirective];

/// The rules of the schema file `text`, or the code and message of its first error (§8.1).
pub fn load(text: &str) -> Result<BatchRules, (Code, String)> {
    let (file, wrong) = syntax::parse_for_rules(text).map_err(|e| {
        let code = if READ_CODES.contains(&e.code) { e.code } else { Code::SchemaSyntax };
        (code, e.to_string())
    })?;
    let mut wrong = wrong.map(|(_, code, _)| code);
    let mut leave = Unresolved::default();
    // Without the definitions that don't resolve, found one after the other:
    // one that names what isn't there is left out, so that what reaches it is
    // found next; one that is wrong in another way (`type R = R`) stays, as `Any`.
    loop {
        let e = match compile_alone(text, file.clone(), &leave) {
            Ok(schema) => return Ok(BatchRules { schema, wrong }),
            Err(e) => e,
        };
        let code = e.fail.code;
        let place = e.def.map(|d| d as usize);
        let new = |place: &usize| !leave.left_out.contains(place) && !leave.any.contains(place);
        match place.filter(new).filter(|_| !matches!(code, Code::SchemaTooLarge | Code::StepBudget)) {
            Some(place) => {
                wrong.get_or_insert(code);
                match code {
                    Code::UnknownType | Code::UnknownParameter | Code::DuplicateType => leave.left_out.insert(place),
                    _ => leave.any.insert(place),
                };
            }
            None => {
                let at = syntax::error(text, e.fail.pos, code, e.fail.reason);
                return Err((code, at.to_string()));
            }
        }
    }
}

impl BatchRules {
    /// The schema of the file, its types that don't resolve left out, or
    /// the code of core §14 that `=TYPE` lines give for one that breaks it.
    pub fn schema(&self) -> Result<&Schema, Code> {
        self.wrong.map_or(Ok(&self.schema), Err)
    }

    /// The compiled rules of the file, if it has any.
    pub fn compiled(&self) -> Option<&super::Compiled> {
        self.schema.files()[0].rules()
    }

    /// The names of the file's types, in source order.
    pub fn types(&self) -> impl Iterator<Item = &str> {
        self.schema.definitions().iter().map(|d| &*d.name)
    }

    /// The value `TYPE(s)`, checked by the rule of `ty` only, not by its
    /// shape: its tag clause (which rejects it, as it has a payload), then
    /// the clause of its case `ty`. None if the file has no type `ty`.
    pub fn check(&self, ty: &str, s: &str) -> Option<Result<(), String>> {
        let rule = self.schema.type_rule(self.schema.definition(ty)?.template);
        let value = Value::string(s).and_then(|s| Value::variant(ty, vec![s]));
        Some(match (rule, value) {
            (None, _) => Ok(()),
            (Some(rule), Ok(v)) => rule.program.check(rule.index, &v, &mut 0),
            (_, Err(e)) => Err(e.to_string()),
        })
    }

    /// The value without payload whose tag is `tag`, checked by the tag
    /// clause of `ty` alone (§4.3); a type without one accepts it. None if
    /// the file has no type `ty`.
    pub fn check_tag(&self, ty: &str, tag: &str) -> Option<Result<(), String>> {
        let rule = self.schema.type_rule(self.schema.definition(ty)?.template);
        Some(rule.map_or(Ok(()), |rule| rule.program.check_tag(rule.index, tag)))
    }

    /// The haus text `text` decoded as `ty`, every rule included, as an
    /// `=TYPE` line says it.
    fn decode(&self, ty: &str, text: &str) -> String {
        if let Some(code) = self.wrong {
            return format!("err {}", code.as_str());
        }
        let value = match haus::parse_one(text) {
            Ok(v) => v,
            Err(e) => return format!("err {}", e.code.as_str()),
        };
        // The type's own rule rejects at `$`; another's (`type Alias = Pos`) gives `at $`.
        let id = self.schema.definition(ty).map(|d| &*d.id);
        match self.schema.decode(ty, &value) {
            Ok(_) => "ok".to_owned(),
            Err(e) if e.code == Code::RuleRejected => {
                let own = e.rejection().is_some_and(|r| Some(r.type_id()) == id);
                match (e.path_string().as_str(), own) {
                    ("$", true) => format!("no {}", hex(&e.message)),
                    (path, _) => format!("at {path} {}", hex(&e.message)),
                }
            }
            Err(e) => format!("err {}", e.code.as_str()),
        }
    }
}

/// The output of a batch runner for one rules file (`rules`, its bytes)
/// and its cases, `key` being its number written with five digits:
/// `KEY load ok` and a line per counted case line (`KEY i ok`,
/// `KEY i no HEX`, `KEY i at PATH HEX`, `KEY i err CODE`), or
/// `KEY load err CODE` alone (Appendix A).
///
/// A case line is split at its spaces: the first field is `TYPE`, `@TYPE`
/// or `=TYPE`, the second `HEX` (empty when missing); lines of only
/// whitespace are skipped. `TYPE` tests the value `TYPE(s)` and `@TYPE` the
/// value without payload whose tag is `s`, each with the type's rule only;
/// `=TYPE` decodes the haus text `s` as `TYPE` with the schema decoder (the
/// shape, the parts' rules inside out, then the type's own), with the
/// schema of the file.
pub fn run(key: &str, rules: &[u8], cases: &str) -> String {
    let Ok(text) = std::str::from_utf8(rules) else { return format!("{key} load err invalid-utf8\n") };
    let rules = match load(text) {
        Ok(rules) => rules,
        Err((code, _)) => return format!("{key} load err {}\n", code.as_str()),
    };
    let counted = cases.lines().filter(|l| !l.bytes().all(|b| b.is_ascii_whitespace()));
    let lines = counted.enumerate().map(|(i, line)| format!("{key} {i} {}\n", case(&rules, line)));
    std::iter::once(format!("{key} load ok\n")).chain(lines).collect()
}

const NOT_A_TYPE: &str = "not a type of these rules";

fn hex(s: &str) -> String {
    s.bytes().map(|b| format!("{b:02x}")).collect()
}

/// Lowercase hex only: an odd length or another character is no hex.
fn unhex(h: &str) -> Option<Vec<u8>> {
    let digit = |c: u8| match c {
        b'0'..=b'9' => Some(c - b'0'),
        b'a'..=b'f' => Some(c - b'a' + 10),
        _ => None,
    };
    let bs = h.as_bytes();
    match bs.len() % 2 {
        0 => bs.chunks(2).map(|p| Some(digit(p[0])? * 16 + digit(p[1])?)).collect(),
        _ => None,
    }
}

/// One case line's result.
fn case(rules: &BatchRules, line: &str) -> String {
    let mut fields = line.split(' ');
    let ty = fields.next().unwrap_or_default();
    let h = fields.next().unwrap_or_default();
    let text = match unhex(h).map(String::from_utf8) {
        Some(Ok(text)) => text,
        Some(Err(_)) => return "err invalid-utf8".to_owned(),
        None => return "err bad-hex".to_owned(),
    };
    let verdict = |r: Option<Result<(), String>>| match r {
        None => format!("no {}", hex(NOT_A_TYPE)),
        Some(Ok(())) => "ok".to_owned(),
        Some(Err(message)) => format!("no {}", hex(&message)),
    };
    if let Some(ty) = ty.strip_prefix('@') {
        return verdict(rules.check_tag(ty, &text));
    }
    if let Some(ty) = ty.strip_prefix('=') {
        return match rules.schema.definition(ty) {
            None => format!("no {}", hex(NOT_A_TYPE)),
            Some(_) => rules.decode(ty, &text),
        };
    }
    verdict(rules.check(ty, &text))
}
