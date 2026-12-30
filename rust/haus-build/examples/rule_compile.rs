//! The load side of the Roc rule runner (roc/scripts/rule-runner.sh): Roc
//! loads no schema at run time, so for the batch format of the rule
//! language (test-suite/rules/formats.md, Appendix A) this helper runs every load check of
//! §8 on each rules file, with haus-fmt-schema as haus-gen does, and writes
//! the compiled rules for the Roc runner (roc/rules-runner) to check every
//! case with the Roc rule engine (roc/package/Rules.roc).
//!
//!   cargo build --release -p haus-fmt-build --example rule_compile
//!   target/release/examples/rule_compile DIR N | roc-rule-runner DIR N
//!
//! For each k in 0…N−1 (five digits, 00000), it reads DIR/k.rules (and
//! DIR/k.cases, only to see whether it has `=TYPE` lines) and writes one
//! haus value on standard output, followed by a comma (a stream):
//!
//! - `Failed("CODE")`: the file doesn't load, with the code of its first error;
//! - `Loaded { program: x"…", types: { T: Some(0), U: None }, schema: … }`:
//!   the program (`haus_build::roc::rules_bytes`) and, for each type of the
//!   file, the index of its rule in it. `schema` is for `=TYPE` lines, which
//!   decode a whole value: `NotNeeded` when the cases have none,
//!   `Unresolved("CODE")` when the file's types don't resolve (core §14), or
//!   `Resolved { program, named, instances }`: the file's types as resolved
//!   (spreads, aliases, record cases; see `ty`), each named type with its
//!   id and the index of its rule, and the definitions by name.
//!
//! Exit status 0 unless the input can't be read.

use haus::{ByteString, ErrorCode, Limits, Value};
use haus_build::roc::rules_bytes;
use haus_schema::rulelang::batch;
use haus_schema::{InstanceId, Payload, Record, Schema, Type, TypeId};
use std::collections::HashMap;
use std::io::Write as _;
use std::path::Path;

/// No limit on what is written: the Roc runner reads it with limits as large.
fn unlimited() -> Limits {
    Limits { max_text_length: usize::MAX, ..Limits::default() }
}

fn text(s: &str) -> Value {
    Value::String(haus::Text::with_limits(s, &unlimited()).expect("any text, without limits"))
}

fn bytes(b: Vec<u8>) -> Value {
    Value::Bytes(ByteString::with_limits(b, &unlimited()).expect("any bytes, without limits"))
}

fn tag(name: &str, args: Vec<Value>) -> Value {
    Value::variant(name, args).expect("a tag of this helper")
}

fn record(fields: Vec<(String, Value)>) -> Value {
    Value::Record(haus::Record::from_fields_with(fields, &unlimited()).expect("unique keys"))
}

fn array(items: Vec<Value>) -> Value {
    Value::Array(haus::List::with_limits(items, &unlimited()).expect("any array, without limits"))
}

fn number(n: usize) -> Value {
    Value::number(&n.to_string()).expect("a whole number")
}

fn boolean(b: bool) -> Value {
    tag(if b { "True" } else { "False" }, vec![])
}

fn option(x: Option<u32>) -> Value {
    match x {
        Some(i) => tag("Some", vec![number(i as usize)]),
        None => tag("None", vec![]),
    }
}

/// One rules file, compiled, as the value the Roc runner reads.
fn compile(rules: &[u8], cases: &str) -> Value {
    let Ok(source) = std::str::from_utf8(rules) else { return tag("Failed", vec![text("invalid-utf8")]) };
    let loaded = match batch::load(source) {
        Ok(loaded) => loaded,
        Err((code, _)) => return tag("Failed", vec![text(code.as_str())]),
    };
    let compiled = loaded.compiled();
    // As haus-gen: a rule the Roc rule engine can't check is an error.
    let Ok(program) = compiled.map(rules_bytes).transpose() else {
        return tag("Failed", vec![text(ErrorCode::RuleTooLarge.as_str())]);
    };
    let rule_of = |name: &str| option(compiled.and_then(|c| c.rule_of(name)));
    let types = loaded.types().map(|name| (name.to_owned(), rule_of(name))).collect::<HashMap<_, _>>();
    let whole = cases.lines().any(|l| l.starts_with('='));
    let schema = match whole {
        false => tag("NotNeeded", vec![]),
        true => match loaded.schema() {
            Ok(schema) => resolved(schema),
            Err(code) => tag("Unresolved", vec![text(code.as_str())]),
        },
    };
    let fields = vec![
        ("program".to_owned(), bytes(program.unwrap_or_default())),
        ("types".to_owned(), record(types.into_iter().collect())),
        ("schema".to_owned(), schema),
    ];
    tag("Loaded", vec![record(fields)])
}

/// The schema's own types, as resolved, and the named types they reach.
fn resolved(schema: &Schema) -> Value {
    let file = &schema.files()[0];
    let rules = file.rules();
    let program = rules.and_then(|c| rules_bytes(c).ok()).unwrap_or_default();
    let mut instances = Instances { schema, index: HashMap::new(), order: vec![] };
    // A value is decoded with a type without parameters only.
    let plain = || file.definitions().iter().filter(|d| d.params.is_empty());
    let named = plain().map(|d| (d.name.to_string(), number(instances.of(d.template)))).collect();
    // The rule of each own type without parameters, by its template.
    let ruled: HashMap<InstanceId, u32> =
        plain().filter_map(|d| Some((d.template, rules?.rule_of(&d.name)?))).collect();
    let mut out = vec![];
    // The list grows as the types are written: each named type once.
    while out.len() < instances.order.len() {
        let id = instances.order[out.len()];
        let instance = schema.instance(id);
        let body = instances.ty(instance.body);
        out.push(record(vec![
            ("id".to_owned(), text(&instance.id)),
            ("rule".to_owned(), option(ruled.get(&id).copied())),
            ("body".to_owned(), body),
        ]));
    }
    let fields = vec![
        ("program".to_owned(), bytes(program)),
        ("named".to_owned(), record(named)),
        ("instances".to_owned(), array(out)),
    ];
    tag("Resolved", vec![record(fields)])
}

/// The named types written so far, each with its index.
struct Instances<'s> {
    schema: &'s Schema,
    index: HashMap<InstanceId, usize>,
    order: Vec<InstanceId>,
}

impl Instances<'_> {
    fn of(&mut self, id: InstanceId) -> usize {
        *self.index.entry(id).or_insert_with(|| {
            self.order.push(id);
            self.order.len() - 1
        })
    }

    /// A type: a built-in type by its name (`Int32`), `Time("Date")`,
    /// `Array(T)`, `Map(T)`, `Maybe(T)`, `Secret(T)`, `Record(closed, [Field(key,
    /// optional, T), …])`, `Variant(open, [Case(tag, payload), …])` with the
    /// payload `NoPayload`, `RecordCase(Record(…))`, `Named(T)` or `Args([T, …])`,
    /// `Ref(i)` for a named type.
    fn ty(&mut self, t: TypeId) -> Value {
        match self.schema.ty(t) {
            Type::Builtin(b) => tag(b.name(), vec![]),
            Type::Time(name) => tag("Time", vec![text(name)]),
            Type::Array(a) => tag("Array", vec![self.ty(*a)]),
            Type::Map(a) => tag("Map", vec![self.ty(*a)]),
            Type::Maybe(a) => tag("Maybe", vec![self.ty(*a)]),
            Type::Secret(a) => tag("Secret", vec![self.ty(*a)]),
            Type::Record(r) => self.record(r),
            Type::Variant(v) => {
                let cases = v
                    .cases
                    .iter()
                    .map(|c| {
                        let payload = match &c.payload {
                            Payload::None => tag("NoPayload", vec![]),
                            Payload::Record(t) => match self.schema.ty(*t) {
                                Type::Record(r) => tag("RecordCase", vec![self.record(r)]),
                                _ => tag("Named", vec![self.ty(*t)]),
                            },
                            Payload::Positional(ts) => {
                                tag("Args", vec![array(ts.iter().map(|t| self.ty(*t)).collect())])
                            }
                        };
                        tag("Case", vec![text(&c.tag), payload])
                    })
                    .collect();
                tag("Variant", vec![boolean(v.open), array(cases)])
            }
            Type::Ref(id) => tag("Ref", vec![number(self.of(*id))]),
            Type::Param(_) | Type::Applied(..) => unreachable!("only in the template of a generic type"),
        }
    }

    fn record(&mut self, r: &Record) -> Value {
        let fields =
            r.fields.iter().map(|f| tag("Field", vec![text(&f.key), boolean(f.optional), self.ty(f.ty)])).collect();
        tag("Record", vec![boolean(r.closed), array(fields)])
    }
}

fn run(dir: &Path, n: usize) -> Result<(), String> {
    let mut out = std::io::stdout().lock();
    for k in (0..n).map(|k| format!("{k:05}")) {
        let rules = std::fs::read(dir.join(format!("{k}.rules"))).map_err(|e| format!("{k}.rules: {e}"))?;
        let cases = std::fs::read_to_string(dir.join(format!("{k}.cases"))).map_err(|e| format!("{k}.cases: {e}"))?;
        // A panic is a bug: the file is reported as failed, and on to the next.
        let value = std::panic::catch_unwind(|| compile(&rules, &cases)).unwrap_or_else(|_| {
            eprintln!("rule_compile: {k}: panicked");
            tag("Failed", vec![text("panicked")])
        });
        let line = haus::ser::write(&value) + ",\n";
        if let Err(e) = out.write_all(line.as_bytes()) {
            if e.kind() == std::io::ErrorKind::BrokenPipe {
                return Ok(());
            }
            return Err(e.to_string());
        }
    }
    out.flush().map_err(|e| e.to_string())
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let done = match args.as_slice() {
        [dir, n] => match n.parse::<usize>() {
            Ok(n) => run(Path::new(dir), n),
            Err(_) => usage(),
        },
        _ => usage(),
    };
    if let Err(e) = done {
        eprintln!("rule_compile: {e}");
        std::process::exit(1);
    }
}

fn usage() -> ! {
    eprintln!("usage: rule_compile DIR N");
    std::process::exit(2);
}
