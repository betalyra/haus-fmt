## Showcase: decoding haus data into Roc's structural types.
##
## haus variants map to Roc tag unions and haus records to Roc records. Both
## are structural in Roc, like in haus, so no class or wrapper declarations
## are needed: a tag union type is just the set of tags.
import haus.Decimal
import haus.StdTime
import haus.Value
import haus.Decode
import "../../../examples/events.haus" as stream_src : Str

Shop := [].{

	## The server decodes only the user events it handles. Any other tag in
	## the stream lands in `Unknown`, the open part of the variant.
	decode_user_event : Value -> Try(UserEvent, Decode.Error)
	decode_user_event = |v| match v.view() {
		Tag("UserCreated", _) => {
			fs = Decode.record(v)?
			Ok(UserCreated({ id: Decode.field(fs, "id", Decode.u64)?, email: Decode.field(fs, "email", Decode.str)?, at: Decode.field(fs, "at", Decode.instant)? }))
		}
		Tag("UserRenamed", _) => {
			fs = Decode.record(v)?
			Ok(UserRenamed({ id: Decode.field(fs, "id", Decode.u64)?, from: Decode.field(fs, "from", Decode.str)?, to: Decode.field(fs, "to", Decode.str)?, at: Decode.field(fs, "at", Decode.instant)? }))
		}
		Tag(tag, _) => Ok(Unknown(tag))
		_ => Decode.expected("a variant", v)
	}

	## A consumer that knows more tags, e.g. an analytics service.
	decode_app_event : Value -> Try(AppEvent, Decode.Error)
	decode_app_event = |v| match v.view() {
		Tag("PaymentReceived", _) => {
			fs = Decode.record(v)?
			Ok(PaymentReceived({ id: Decode.field(fs, "id", Decode.u64)?, amount: Decode.field(fs, "amount", money)?, at: Decode.field(fs, "at", Decode.instant)? }))
		}
		Tag("Heartbeat", []) => Ok(Heartbeat)
		_ =>
		# Reuse the user-event decoder: its result type is a subset of ours.
			match decode_user_event(v)? {
				UserCreated(e) => Ok(UserCreated(e))
				UserRenamed(e) => Ok(UserRenamed(e))
				Unknown(tag) => Ok(Unknown(tag))
			}
	}

	## Works for ANY tag union that contains these two user events, with any
	## extra fields on their records: the open union `..others` and the open
	## records `..` are Roc's row polymorphism.
	describe_user : [UserCreated({ id : U64, email : Str, .. }), UserRenamed({ id : U64, to : Str, .. }), ..others] -> Str
	describe_user = |event| match event {
		UserCreated({ id, email, .. }) => "user ${id.to_str()} created (${email})"
		UserRenamed({ id, to, .. }) => "user ${id.to_str()} renamed to ${to}"
		_ => "-"
	}

	## Any record with an `id` field.
	id_of : { id : U64, .. } -> U64
	id_of = |record| record.id
}

## `Money(19.99, EUR)` as a record. (The full @haus-fmt/money package, generated
## from its schema, is in extensions/money/roc; see examples/order.)
money : Value -> Try({ amount : Decimal, currency : Str }, Decode.Error)
money = |v| match v.view() {
	Tag("Money", [amount, currency]) => Ok({ amount: Decode.arg("Money", 0, amount, Decode.decimal)?, currency: Decode.arg("Money", 1, currency, Decode.tag_name)? })
	_ => Decode.expected("Money(Decimal, Currency)", v)
}

UserEvent : [
	UserCreated({ id : U64, email : Str, at : StdTime.Instant }),
	UserRenamed({ id : U64, from : Str, to : Str, at : StdTime.Instant }),
	Unknown(Str),
]

AppEvent : [
	UserCreated({ id : U64, email : Str, at : StdTime.Instant }),
	UserRenamed({ id : U64, from : Str, to : Str, at : StdTime.Instant }),
	PaymentReceived({ id : U64, amount : { amount : Decimal, currency : Str }, at : StdTime.Instant }),
	Heartbeat,
	Unknown(Str),
]

# ── showcase, run with `roc test` ────────────────────────────

# The server's view of examples/events.haus: PaymentReceived and Heartbeat
# aren't user events, so they decode as Unknown.
expect {
	t1 = match StdTime.Instant.make("2026-11-07T10:00:00Z") {
		Ok(t) => t
		Err(_) => crash "bad instant"
	}
	t2 = match StdTime.Instant.make("2026-11-07T10:05:12Z") {
		Ok(t) => t
		Err(_) => crash "bad instant"
	}
	events = Decode.all(stream_src, Shop.decode_user_event)
	events
		== Ok([
			UserCreated({ id: 42, email: "jan@example.com", at: t1 }),
			UserRenamed({ id: 42, from: "Jan", to: "Jan S.", at: t2 }),
			Unknown("PaymentReceived"),
			Unknown("Heartbeat"),
		])
}

# The analytics view of the same stream knows every tag.
expect {
	events = Decode.all(stream_src, Shop.decode_app_event)
	match events {
		Ok([_, _, PaymentReceived({ amount, .. }), Heartbeat]) => amount.amount.to_str() == "19.99" and amount.currency == "EUR"
		_ => False
	}
}

# One handler, two different union types.
expect {
	t = match StdTime.Instant.make("2026-11-07T10:00:00Z") {
		Ok(v) => v
		Err(_) => crash "bad instant"
	}
	server : UserEvent
	server = UserRenamed({ id: 42, from: "Jan", to: "Jan S.", at: t })
	analytics : AppEvent
	analytics = UserCreated({ id: 7, email: "ada@example.com", at: t })
	Shop.describe_user(server) == "user 42 renamed to Jan S." and Shop.describe_user(analytics) == "user 7 created (ada@example.com)"
}

# One accessor, records of different shapes.
expect Shop.id_of({ id: 1, email: "a@b" }) + Shop.id_of({ id: 2, amount: { amount: "1", currency: "EUR" } }) == 3

# Mismatches report where they happened.
expect Decode.all("UserCreated { id: 1, at: Instant(\"x\") },", Shop.decode_user_event) == Err(Decode({ code: "missing-field", reason: "missing field 'email'", path: "[0]", detail: None }))
expect Decode.all("Heartbeat, UserRenamed { id: \"42\" },", Shop.decode_user_event) == Err(Decode({ code: "type-mismatch", reason: "expected a number (UInt64), found a string", path: "[1].id", detail: None }))
expect Decode.all("UserCreated(1)", Shop.decode_user_event) == Err(Decode({ code: "type-mismatch", reason: "expected a record, found variant UserCreated", path: "[0]", detail: None }))
expect {
	match Decode.all("{ ok: true }", Shop.decode_user_event) {
		Err(Syntax({ line: 1, column: 7, .. })) => True
		_ => False
	}
}
