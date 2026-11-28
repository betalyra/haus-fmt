package haus

// Secrets are not values (spec §15, "Secrets"): a [Value] can't hold one.
// Decoding with a schema gives a secret in a type of its own, which hides
// it when printed, logged or converted to JSON (package schema: Decoded,
// and Secret[T] for typed decoding), and encoding with the schema refuses
// it unless the program asks to reveal secrets. So the writers, the
// canonical form, the hash, equality and order of this package never meet
// one.
