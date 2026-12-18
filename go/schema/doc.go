// Package schema reads haus schema files (.schema.haus, spec §14) with their
// imports (spec §13.3), and decodes and encodes values with their types
// (spec §15).
//
// Reading is apart from compiling (spec/packages.md §2): [ReadSources]
// reads a schema file and its relative imports, [ReadPackage] and
// [ReadPackages] read packages, and [NewSources] and [NewPackage] make the
// same from plain data. [Compile] reads no file: it is given the sources and
// the packages ([WithPackage]); the standard modules std/time and std/uuid
// and the official packages @haus-fmt/money, @haus-fmt/geo and @haus-fmt/net are built in.
// [Parse] compiles a schema from text. Every rule of spec §14 and §13.3 is
// checked when a schema is compiled, and the rules of its types
// (spec/rules.md) are loaded, so a [Schema] decodes in time linear in the
// input.
//
//	sources, err := schema.ReadSources("order.schema.haus")
//	s, err := schema.Compile(sources, schema.WithPackage(acme), schema.WithCodec(schema.InstantTime))
//	order, err := s.Type("Order")
//	decoded, err := order.Parse(src)
//
// [Type.Decode] gives the value an encoder writes back: integers in decimal
// (-0 as 0), floats in their one spelling, the fields an open record
// doesn't list left out, and everything else as it was, each secret hidden
// ([Decoded]). Errors are *haus.Error values with a code (spec §17) and the
// path of the failing value ($.items[2].price). A type's rule, written in
// the rule language in its schema (a package's, a standard module's or the
// application's own), is checked on that value by the rule engine, always,
// before any codec: a value it rejects is rule-rejected, with the type's id
// in [haus.Error.Type] and the rule's message; a std/time string its rule
// rejects is invalid-time ([CheckTime]). [Codec] chooses host types
// (spec §13.4): [Decode] and [DecodeAs] give them, [EncodeFrom] encodes
// them; a codec's own error is codec-rejected, with the codec's type id and
// the error as [haus.Error.Cause] (errors.As and errors.Is reach it).
// [Secret] holds a value that is never printed.
//
// [Type.ToJSON] and [Type.FromJSON] write and read a type's schema-based
// JSON (spec §16.3), the JSON a JSON consumer expects. [Schema.CheckText]
// reports every problem of a data file with its position, and hints for
// fields and tags an open type doesn't list and for deprecated ones.
package schema
