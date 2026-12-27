## The depth limit when schema-based JSON is read is that of the haus value
## (spec §7.3, §16 "Limits"), whatever brackets JSON writes for it: every way a
## value holds another one (rust/haus-build-tests/levels.schema.haus).
import haus.Decode
import haus.Encode
import haus.FromJson
import haus.ToJson
import haus.Value
import Levels

LevelsTest := [].{

	## Members of a `Node`, and the levels of the haus value of the node with it.
	members : List((Str, U64))
	members = [
		("\"maybe\":null", 1),
		("\"twice\":{\"_tag\":\"None\"}", 1),
		("\"variant\":{\"_tag\":\"Unit\"}", 1),
		("\"any\":{\"_tag\":\"T\"}", 1),
		("\"ignored\":[[]]", 1),
		("\"record\":{}", 2),
		("\"maybe\":{}", 2),
		("\"twice\":{\"_tag\":\"Some\",\"value\":null}", 2),
		("\"twice\":{\"_tag\":\"Some\",\"value\":{}}", 3),
		("\"array\":[]", 2),
		("\"array\":[{}]", 3),
		("\"map\":{}", 2),
		("\"map\":{\"k\":{}}", 3),
		("\"variant\":{\"_tag\":\"Fields\"}", 2),
		("\"variant\":{\"_tag\":\"Fields\",\"node\":{}}", 3),
		("\"variant\":{\"_tag\":\"Named\"}", 2),
		("\"variant\":{\"_tag\":\"Named\",\"maybe\":{}}", 3),
		("\"variant\":{\"_tag\":\"One\",\"value\":[]}", 3),
		("\"variant\":{\"_tag\":\"Two\",\"values\":[1,{}]}", 3),
		("\"variant\":{\"_tag\":\"New\",\"a\":1}", 2),
		("\"variant\":{\"_tag\":\"New\",\"a\":[]}", 3),
		("\"variant\":{\"_tag\":\"New\",\"_args\":[\"x\"]}", 2),
		("\"variant\":{\"_tag\":\"New\",\"_args\":[{\"_rec\":{}}]}", 2),
		("\"variant\":{\"_tag\":\"New\",\"_args\":[[]]}", 3),
		("\"result\":{\"_tag\":\"Err\",\"value\":1}", 2),
		("\"result\":{\"_tag\":\"Ok\",\"value\":{}}", 2),
		("\"any\":[]", 2),
		("\"any\":{\"_rec\":{}}", 2),
		("\"any\":{\"_tag\":\"T\",\"_args\":[\"x\"]}", 2),
		("\"any\":{\"_tag\":\"T\",\"_args\":[{\"_rec\":{}}]}", 2),
		("\"any\":[[]]", 3),
		("\"maybeAny\":{\"_rec\":{}}", 2),
		("\"maybeAny\":[]", 3),
		("\"maybeMap\":{\"k\":1}", 2),
		("\"date\":\"2026-01-01\"", 2),
		("\"maybeDate\":\"2026-01-01\"", 3),
		("\"uuid\":\"01890a5d-ac96-774b-bcce-b302099a8057\"", 2),
		("\"secret\":{}", 2),
		("\"maybeSecret\":{}", 2),
		("\"maybeSecret\":{\"array\":[]}", 3),
	]

	## The node with `member`, in `n` others.
	within : Str, U64 -> Str
	within = |member, n| "${"{\"maybe\":".repeat(n)}{${member}}${"}".repeat(n)}"

	at_depth : U64 -> Value.Limits
	at_depth = |max_depth| { ..Value.default_limits, max_depth }

	## Reads `text` with the depth limit `max_depth`; what was read is written with it again.
	read : Str, U64 -> Try({}, Str)
	read = |text, max_depth| {
		limits = LevelsTest.at_depth(max_depth)
		match FromJson.one_with(text, limits, |j| FromJson.within_limits(j, Levels.read_json_node, Levels.encode_node, limits)) {
			Ok(node) =>
				if Encode.value_with(node, Encode.reveal_secrets(Levels.encode_node), limits).is_ok() and ToJson.to_str_with(node, Encode.reveal_secrets(Levels.to_json_node), limits).is_ok() {
					Ok({})
				} else {
					Err("not written again")
				}
			Err(Decode(e)) => Err(e.code)
			Err(Syntax(e)) => Err(e.code)
		}
	}

	## Whether a member's node is read at the limit `max_depth`, and refused one level deeper.
	at_the_limit : Str, U64, U64 -> Bool
	at_the_limit = |member, levels, max_depth| {
		accepted = max_depth < levels or LevelsTest.read(LevelsTest.within(member, max_depth - levels), max_depth) == Ok({})
		deeper = if (max_depth + 1 > levels) max_depth + 1 - levels else 0
		refused = match LevelsTest.read(LevelsTest.within(member, deeper), max_depth) {
			Err("nesting-too-deep") => True
			Err("invalid-secret") => member.contains("ecret")
			_ => False
		}
		accepted and refused
	}
}

expect [1, 2, 3, 8].all(|max_depth| LevelsTest.members.all(|(member, levels)| LevelsTest.at_the_limit(member, levels, max_depth)))

# A case without a schema-based JSON form is an error at its place in the haus value, or at the secret around it.
expect {
	written = Decode.one("Some(Ok(Odd { _tag: 1 }))", Levels.decode_plain).map_ok(|x| ToJson.to_str(x, Encode.reveal_secrets(Levels.to_json_plain)).map_ok(|_| {}).map_err(|e| (e.code, e.path)))
	written.ok_or(Ok({})) == Err(("no-json-form", "(Some)[0](Ok)[0]"))
}
expect {
	written = Decode.one("{ key: Some([Odd { _tag: 1 }]) }", Levels.decode_hidden).map_ok(|x| ToJson.to_str(x, Encode.reveal_secrets(Levels.to_json_hidden)).map_ok(|_| {}).map_err(|e| (e.code, e.path)))
	written.ok_or(Ok({})) == Err(("invalid-secret", ".key(Some)[0]"))
}
