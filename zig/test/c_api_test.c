/*
 * The C ABI (include/haus.h), tested from C: every function, every status
 * and the error paths, with ownership as a C program uses it. Run by
 * `zig build test` (the arguments are the paths of ../extensions,
 * ../examples and this directory, for the schema builds).
 */
#include "haus.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int failures = 0;
static int checks = 0;

#define CHECK(cond)                                                       \
    do {                                                                  \
        checks++;                                                         \
        if (!(cond)) {                                                    \
            failures++;                                                   \
            fprintf(stderr, "%s:%d: CHECK failed: %s\n", __FILE__, __LINE__, #cond); \
        }                                                                 \
    } while (0)

#define S(lit) lit, (sizeof(lit) - 1)

static int eq(const char *p, size_t len, const char *want) {
    return p != NULL && len == strlen(want) && memcmp(p, want, len) == 0;
}

/* Whether the `len` bytes at `p`, which no zero byte ends, contain `want`. */
static int has(const char *p, size_t len, const char *want) {
    size_t n = strlen(want);
    for (size_t i = 0; i + n <= len; i++)
        if (memcmp(p + i, want, n) == 0) return 1;
    return 0;
}

static int code_is(const haus_error *err, const char *code) {
    return strcmp(err->code, code) == 0;
}

/* The canonical form of a value, compared and freed. */
static int canonical_is(const haus_value *v, const char *want) {
    char *out = NULL;
    size_t len = 0;
    haus_error err;
    if (haus_value_canonical(v, &out, &len, &err) != HAUS_OK) return 0;
    int ok = eq(out, len, want);
    haus_free(out, len);
    return ok;
}

static void test_text_functions(void) {
    haus_error err;
    char *out = NULL;
    size_t len = 0;
    CHECK(haus_canonical(S("{ b: 1, a: 0x10 }"), &out, &len, &err) == HAUS_OK);
    CHECK(eq(out, len, "{a:16,b:1}\n"));
    haus_free(out, len);
    CHECK(haus_canonical(S("[1 2]"), &out, &len, &err) == HAUS_ERROR);
    CHECK(code_is(&err, "missing-comma") && err.line == 1 && err.column == 4);
    CHECK(haus_canonical(NULL, 3, &out, &len, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_canonical(S("1"), NULL, &len, &err) == HAUS_INVALID_ARGUMENT);

    char hash[65];
    CHECK(haus_hash_all(NULL, 0, hash, &err) == HAUS_OK);
    CHECK(strcmp(hash, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855") == 0);
    CHECK(haus_hash_all(S("\"\xff\""), hash, &err) == HAUS_ERROR && code_is(&err, "invalid-utf8") && err.line == 0);
    CHECK(haus_hash_all(S("1"), NULL, &err) == HAUS_INVALID_ARGUMENT);

    CHECK(haus_format(S("{a:1}"), HAUS_COMPACT, 2, 80, &out, &len, &err) == HAUS_OK);
    CHECK(eq(out, len, "{ a: 1 }\n"));
    haus_free(out, len);
    /* The file is a stream: a single item has a comma after it too (spec §11). */
    CHECK(haus_format(S("{a:1}"), HAUS_COMPACT | HAUS_STREAM, 2, 80, &out, &len, &err) == HAUS_OK);
    CHECK(eq(out, len, "{ a: 1 },\n"));
    haus_free(out, len);
    CHECK(haus_format(S("{a:1}"), HAUS_PRETTY | HAUS_STREAM, 2, 80, &out, &len, &err) == HAUS_OK);
    CHECK(eq(out, len, "{\n  a: 1,\n},\n"));
    haus_free(out, len);
    CHECK(haus_format(S("{a:1}"), 9, 2, 80, &out, &len, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_format(S("{a:1}"), 3 | HAUS_STREAM, 2, 80, &out, &len, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_format(S("{a:1}"), HAUS_PRETTY, 2, -1, &out, &len, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_format(S("{a:"), HAUS_PRETTY, 2, 80, &out, &len, &err) == HAUS_ERROR);
    CHECK(strcmp(haus_spec_version(), "draft of 1.0") == 0);
    /* A NULL error is allowed. */
    CHECK(haus_canonical(S("[1 2]"), &out, &len, NULL) == HAUS_ERROR);
    haus_free(NULL, 0);
}

static void test_parse_and_read(void) {
    haus_error err;
    haus_doc *doc = NULL;
    const haus_value *v = NULL;
    size_t len = 0;
    CHECK(haus_parse(S("Order { id: 0xFF, total: 19.90, note: \"a\\u{0}b\", raw: x\"0aff\", lines: [1, -0, 1e400], s: Shipped }"),
                     &doc, &v, &err) == HAUS_OK);
    CHECK(haus_kind(v) == HAUS_VARIANT);
    CHECK(eq(haus_variant_tag(v, &len), len, "Order"));
    CHECK(haus_len(v) == 1);
    const haus_value *rec = haus_variant_arg(v, 0);
    CHECK(haus_variant_arg(v, 1) == NULL);
    CHECK(haus_kind(rec) == HAUS_RECORD && haus_len(rec) == 6);
    CHECK(eq(haus_record_key(rec, 0, &len), len, "id"));
    CHECK(haus_record_key(rec, 6, &len) == NULL && haus_record_value(rec, 6) == NULL);
    const haus_value *id = haus_record_value(rec, 0);
    CHECK(eq(haus_number(id, &len), len, "255"));
    CHECK(haus_record_get(rec, S("nope")) == NULL);
    CHECK(haus_record_get(v, S("id")) == NULL);
    const haus_value *total = haus_record_get(rec, S("total"));
    CHECK(eq(haus_number(total, &len), len, "19.90"));
    CHECK(haus_string(total, &len) == NULL);
    const haus_value *note = haus_record_get(rec, S("note"));
    CHECK(haus_kind(note) == HAUS_STRING);
    const char *s = haus_string(note, &len);
    CHECK(len == 3 && s[0] == 'a' && s[1] == 0 && s[2] == 'b');
    const uint8_t *raw = haus_bytes(haus_record_get(rec, S("raw")), &len);
    CHECK(len == 2 && raw[0] == 0x0a && raw[1] == 0xff);
    CHECK(haus_bytes(note, &len) == NULL);
    const haus_value *lines = haus_record_get(rec, S("lines"));
    CHECK(haus_kind(lines) == HAUS_ARRAY && haus_len(lines) == 3);
    CHECK(haus_array_get(lines, 3) == NULL && haus_array_get(rec, 0) == NULL);
    CHECK(haus_variant_tag(lines, &len) == NULL);
    CHECK(haus_number(haus_array_get(lines, 0), NULL) != NULL); /* len may be NULL */
    CHECK(haus_kind(NULL) == 0 && haus_len(NULL) == 0 && haus_number(NULL, &len) == NULL);

    int64_t i64 = 0;
    double dbl = 0;
    CHECK(haus_number_int64(id, &i64, &err) == HAUS_OK && i64 == 255);
    CHECK(haus_number_int64(haus_array_get(lines, 1), &i64, &err) == HAUS_OK && i64 == 0);
    CHECK(haus_number_int64(total, &i64, &err) == HAUS_ERROR && code_is(&err, "not-an-integer"));
    CHECK(haus_number_int64(note, &i64, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_number_double(total, &dbl, &err) == HAUS_OK && fabs(dbl - 19.9) < 1e-12);
    CHECK(haus_number_double(haus_array_get(lines, 2), &dbl, &err) == HAUS_ERROR && code_is(&err, "out-of-range"));
    CHECK(haus_number_double(note, &dbl, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_number_double(id, NULL, &err) == HAUS_INVALID_ARGUMENT);
    haus_doc_free(doc);

    haus_doc *big = NULL;
    const haus_value *huge = NULL;
    CHECK(haus_parse(S("99999999999999999999"), &big, &huge, &err) == HAUS_OK);
    CHECK(haus_number_int64(huge, &i64, &err) == HAUS_ERROR && code_is(&err, "out-of-range"));
    haus_doc_free(big);

    /* One value: none or several is not-one-value, at the end. */
    doc = NULL;
    CHECK(haus_parse(S("1, 2"), &doc, &v, &err) == HAUS_ERROR && code_is(&err, "not-one-value"));
    CHECK(err.line == 1 && err.column == 5 && doc == NULL);
    CHECK(haus_parse(S(""), &doc, &v, &err) == HAUS_ERROR && code_is(&err, "not-one-value"));
    CHECK(haus_parse(S("1,"), &doc, &v, &err) == HAUS_OK);
    haus_doc_free(doc);
    CHECK(haus_parse(S("{"), &doc, &v, &err) == HAUS_ERROR && code_is(&err, "unclosed-bracket"));
    CHECK(haus_parse(S("1"), NULL, &v, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_parse(S("\xc3"), &doc, &v, &err) == HAUS_ERROR && code_is(&err, "invalid-utf8"));

    /* A file. */
    CHECK(haus_parse_all(S("1, \"a\", [],"), &doc, &err) == HAUS_OK);
    CHECK(haus_doc_count(doc) == 3 && haus_doc_value(doc, 3) == NULL);
    CHECK(haus_kind(haus_doc_value(doc, 1)) == HAUS_STRING);
    char *out = NULL;
    CHECK(haus_stringify_doc(doc, HAUS_MINIMISED, 0, 0, &out, &len, &err) == HAUS_OK);
    CHECK(eq(out, len, "1,\n\"a\",\n[],\n"));
    haus_free(out, len);
    /* HAUS_STREAM is for files: haus_stringify writes one value. */
    CHECK(haus_stringify(haus_doc_value(doc, 0), HAUS_MINIMISED | HAUS_STREAM, 0, 0, &out, &len, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_stringify_doc(NULL, HAUS_MINIMISED, 0, 0, &out, &len, &err) == HAUS_INVALID_ARGUMENT);
    haus_doc_free(doc);
    CHECK(haus_parse_all(S("1 2"), &doc, &err) == HAUS_ERROR && code_is(&err, "missing-comma"));
    CHECK(haus_parse_all(S("1"), NULL, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_doc_count(NULL) == 0 && haus_doc_value(NULL, 0) == NULL);
    haus_doc_free(NULL);
}

static void test_build_and_write(void) {
    haus_error err;
    haus_doc *doc = haus_doc_new();
    CHECK(doc != NULL);
    const haus_value *n = NULL, *s = NULL, *b = NULL, *arr = NULL, *rec = NULL, *var = NULL;
    CHECK(haus_new_number(doc, S("1E+05"), &n, &err) == HAUS_OK);
    CHECK(canonical_is(n, "1e5"));
    CHECK(haus_new_number(doc, S("0xFF"), &n, &err) == HAUS_OK && canonical_is(n, "255"));
    CHECK(haus_new_number(doc, S("01"), &n, &err) == HAUS_ERROR && code_is(&err, "invalid-number"));
    CHECK(haus_new_number(doc, S(""), &n, &err) == HAUS_ERROR && code_is(&err, "invalid-number"));
    CHECK(haus_new_number(doc, S("1 "), &n, &err) == HAUS_ERROR && code_is(&err, "invalid-number"));
    CHECK(haus_new_number(doc, S("NaN"), &n, &err) == HAUS_ERROR && code_is(&err, "invalid-number"));
    /* A number beyond the default limits is a number, refused when it is
     * built with the limit's code (spec §7, §11); the limits are measured on
     * the normalized literal. */
    char long_number[1200];
    memset(long_number, '7', sizeof long_number);
    const haus_value *too_long = NULL;
    CHECK(haus_new_number(doc, long_number, sizeof long_number, &too_long, &err) == HAUS_ERROR && code_is(&err, "number-too-long"));
    CHECK(too_long == NULL);
    CHECK(haus_new_number(doc, long_number, 1000, &too_long, &err) == HAUS_OK);
    char separated[1199]; /* 600 digits with a '_' between each two: 1000 when normalized */
    for (size_t i = 0; i < sizeof separated; i++) separated[i] = i % 2 ? '_' : '7';
    CHECK(haus_new_number(doc, separated, sizeof separated, &n, &err) == HAUS_OK);
    char hex[842]; /* 0x and 840 f's: more than 1000 digits in decimal */
    memset(hex, 'f', sizeof hex);
    hex[0] = '0';
    hex[1] = 'x';
    CHECK(haus_new_number(doc, hex, sizeof hex, &n, &err) == HAUS_ERROR && code_is(&err, "number-too-long"));
    CHECK(haus_new_number(doc, S("1e6144"), &n, &err) == HAUS_OK && canonical_is(n, "1e6144"));
    CHECK(haus_new_number(doc, S("1e-6144"), &n, &err) == HAUS_OK);
    CHECK(haus_new_number(doc, S("1E+006144"), &n, &err) == HAUS_OK && canonical_is(n, "1e6144"));
    CHECK(haus_new_number(doc, S("1e6145"), &n, &err) == HAUS_ERROR && code_is(&err, "exponent-too-large"));
    CHECK(haus_new_number(doc, S("1e-6145"), &n, &err) == HAUS_ERROR && code_is(&err, "exponent-too-large"));
    CHECK(haus_new_number(doc, S("1e4294967296"), &n, &err) == HAUS_ERROR && code_is(&err, "exponent-too-large"));
    CHECK(haus_new_number(doc, S("-1.5e-99999999999999999999999"), &n, &err) == HAUS_ERROR && code_is(&err, "exponent-too-large"));
    CHECK(haus_new_number(doc, S("1e"), &n, &err) == HAUS_ERROR && code_is(&err, "invalid-number"));
    char *out = NULL;
    size_t len = 0;
    CHECK(haus_new_number(NULL, S("1"), &n, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_new_number(doc, S("1"), NULL, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_new_number(doc, S("42"), &n, &err) == HAUS_OK);

    CHECK(haus_new_string(doc, S("héllo"), &s, &err) == HAUS_OK);
    CHECK(haus_new_string(doc, S("\xff"), &s, &err) == HAUS_ERROR && code_is(&err, "cannot-encode"));
    CHECK(haus_new_string(doc, S("ok"), &s, &err) == HAUS_OK);
    const uint8_t raw[] = {0, 1, 0xfe};
    CHECK(haus_new_bytes(doc, raw, 3, &b, &err) == HAUS_OK);
    CHECK(haus_new_bytes(doc, NULL, 2, &b, &err) == HAUS_INVALID_ARGUMENT);

    const haus_value *xs[] = {n, s, b};
    CHECK(haus_new_array(doc, xs, 3, &arr, &err) == HAUS_OK);
    CHECK(canonical_is(arr, "[42,\"ok\",x\"0001fe\"]"));
    const haus_value *with_null[] = {n, NULL};
    CHECK(haus_new_array(doc, with_null, 2, &arr, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_new_array(doc, NULL, 1, &arr, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_new_array(doc, NULL, 0, &arr, &err) == HAUS_OK && canonical_is(arr, "[]"));
    CHECK(haus_new_array(doc, xs, 3, &arr, &err) == HAUS_OK);

    haus_field fields[] = {{S("b"), n}, {S("a-b"), arr}};
    CHECK(haus_new_record(doc, fields, 2, &rec, &err) == HAUS_OK);
    CHECK(canonical_is(rec, "{\"a-b\":[42,\"ok\",x\"0001fe\"],b:42}"));
    haus_field twice[] = {{S("a"), n}, {S("a"), s}};
    CHECK(haus_new_record(doc, twice, 2, &rec, &err) == HAUS_ERROR && code_is(&err, "duplicate-key"));
    haus_field bad_key[] = {{S("\xff"), n}};
    CHECK(haus_new_record(doc, bad_key, 1, &rec, &err) == HAUS_ERROR && code_is(&err, "cannot-encode"));
    haus_field no_value[] = {{S("a"), NULL}};
    CHECK(haus_new_record(doc, no_value, 1, &rec, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_new_record(doc, fields, 2, &rec, &err) == HAUS_OK);

    const haus_value *payload[] = {rec};
    CHECK(haus_new_variant(doc, S("Point"), payload, 1, &var, &err) == HAUS_OK);
    CHECK(canonical_is(var, "Point{\"a-b\":[42,\"ok\",x\"0001fe\"],b:42}"));
    CHECK(haus_new_variant(doc, S("lower"), NULL, 0, &var, &err) == HAUS_ERROR && code_is(&err, "invalid-tag"));
    CHECK(haus_new_variant(doc, S(""), NULL, 0, &var, &err) == HAUS_ERROR && code_is(&err, "invalid-tag"));
    CHECK(haus_new_variant(doc, S("None"), NULL, 0, &var, &err) == HAUS_OK && canonical_is(var, "None"));
    CHECK(haus_new_variant(doc, S("Point"), payload, 1, &var, &err) == HAUS_OK);

    CHECK(haus_stringify(var, HAUS_PRETTY, 2, 80, &out, &len, &err) == HAUS_OK);
    CHECK(eq(out, len, "Point {\n  b: 42,\n  \"a-b\": [42, \"ok\", x\"0001fe\"],\n}"));
    haus_free(out, len);
    CHECK(haus_stringify(var, HAUS_COMPACT, 2, 80, &out, &len, &err) == HAUS_OK);
    CHECK(eq(out, len, "Point { b: 42, \"a-b\": [42, \"ok\", x\"0001fe\"] }"));
    haus_free(out, len);
    CHECK(haus_stringify(var, 5, 2, 80, &out, &len, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_stringify(NULL, HAUS_PRETTY, 2, 80, &out, &len, &err) == HAUS_INVALID_ARGUMENT);

    /* The default limits apply when a value is built (spec §7, §11): 256
     * levels are built, and written; the 257th is refused where it is built. */
    const haus_value *deep = n;
    for (int i = 0; i < 256; i++) {
        const haus_value *one[] = {deep};
        CHECK(haus_new_array(doc, one, 1, &deep, &err) == HAUS_OK);
    }
    {
        const haus_value *one[] = {deep};
        const haus_value *deeper = NULL;
        CHECK(haus_new_array(doc, one, 1, &deeper, &err) == HAUS_ERROR && code_is(&err, "nesting-too-deep"));
        CHECK(haus_new_variant(doc, S("T"), one, 1, &deeper, &err) == HAUS_ERROR && code_is(&err, "nesting-too-deep"));
    }
    CHECK(haus_stringify(deep, HAUS_MINIMISED, 0, 0, &out, &len, &err) == HAUS_OK);
    haus_free(out, len);
    char hash[65];
    CHECK(haus_value_hash(deep, hash, &err) == HAUS_OK && strlen(hash) == 64);
    CHECK(haus_value_hash(NULL, hash, &err) == HAUS_INVALID_ARGUMENT);
    /* x(n+1) = [x(n), x(n)]: its size more than doubles at each step; the
     * first one over the text limit is refused where it is built. */
    {
        const haus_value *x = NULL;
        CHECK(haus_new_array(doc, NULL, 0, &x, &err) == HAUS_OK);
        int built = 0;
        for (;;) {
            const haus_value *two[] = {x, x};
            if (haus_new_array(doc, two, 2, &x, &err) != HAUS_OK) break;
            built++;
        }
        CHECK(built == 21 && code_is(&err, "text-too-long"));
    }

    /* Equality and order, against a parsed value. */
    haus_doc *parsed = NULL;
    const haus_value *p = NULL;
    CHECK(haus_parse(S("Point { \"a-b\": [42, \"ok\", x\"0001FE\"], b: 0x2A }"), &parsed, &p, &err) == HAUS_OK);
    int r = -9;
    CHECK(haus_value_equals(var, p, &r, &err) == HAUS_OK && r == 1);
    CHECK(haus_value_compare(var, p, &r, &err) == HAUS_OK && r == 0);
    CHECK(haus_value_equals(n, p, &r, &err) == HAUS_OK && r == 0);
    /* By canonical bytes: "42" after "\"ok\"". */
    CHECK(haus_value_compare(n, s, &r, &err) == HAUS_OK && r == 1);
    CHECK(haus_value_compare(s, n, &r, &err) == HAUS_OK && r == -1);
    CHECK(haus_value_equals(n, NULL, &r, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_value_compare(n, p, NULL, &err) == HAUS_INVALID_ARGUMENT);
    char h1[65], h2[65];
    CHECK(haus_value_hash(var, h1, &err) == HAUS_OK && haus_value_hash(p, h2, &err) == HAUS_OK && strcmp(h1, h2) == 0);
    CHECK(haus_value_canonical(NULL, &out, &len, &err) == HAUS_INVALID_ARGUMENT);

    /* Self-describing JSON round trip, and imported JSON. */
    CHECK(haus_to_haus_json(var, &out, &len, &err) == HAUS_OK);
    haus_doc *back = NULL;
    const haus_value *bv = NULL;
    CHECK(haus_from_haus_json(out, len, &back, &bv, &err) == HAUS_OK);
    CHECK(haus_value_equals(var, bv, &r, &err) == HAUS_OK && r == 1);
    haus_free(out, len);
    haus_doc_free(back);
    CHECK(haus_from_haus_json(S("{\"haus\": 2}"), &back, &bv, &err) == HAUS_ERROR);
    CHECK(haus_to_haus_json(NULL, &out, &len, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_import_json(S("{\"a\": 1, \"a\": 2}"), &back, &bv, &err) == HAUS_ERROR && code_is(&err, "duplicate-key"));
    CHECK(haus_import_json(S("{\"a\": [1, \"x\"]}"), &back, &bv, &err) == HAUS_OK && canonical_is(bv, "{a:[1,\"x\"]}"));
    haus_doc_free(back);
    CHECK(haus_import_json(S("{"), &back, &bv, &err) == HAUS_ERROR && code_is(&err, "json-syntax"));
    CHECK(haus_import_json(S("1"), NULL, &bv, &err) == HAUS_INVALID_ARGUMENT);

    haus_doc_free(parsed);
    haus_doc_free(doc);
}

static const char order_schema[] =
    "import std/time (Date)\n"
    "type Order = closed { id: Int, placed: Date, lines: Array Line, pin?: Secret String, @deprecated note?: String }\n"
    "type Line = { sku: String, qty: UInt8 }\n"
    "type Log = Stream Line\n"
    "type Box a = { item: a }\n"
    "@futureattr type Odd = Int\n";

static void test_schema(void) {
    haus_error err;
    haus_schema *schema = NULL;
    CHECK(haus_schema_load(order_schema, sizeof order_schema - 1, &schema, &err) == HAUS_OK);
    CHECK(haus_schema_warning_count(schema) == 1);
    haus_error w;
    CHECK(haus_schema_warning(schema, 0, &w) == HAUS_OK && code_is(&w, "unknown-attribute") && w.line == 6 && w.column == 1);
    CHECK(haus_schema_warning(schema, 1, &w) == HAUS_INVALID_ARGUMENT);
    const haus_type *order = haus_schema_type(schema, "Order");
    const haus_type *log = haus_schema_type(schema, "Log");
    CHECK(order != NULL && log != NULL);
    CHECK(haus_schema_type(schema, "Box") == NULL);  /* generic */
    CHECK(haus_schema_type(schema, "Date") == NULL); /* imported */
    CHECK(haus_schema_type(schema, "Bool") == NULL); /* the prelude's */
    CHECK(haus_schema_type(schema, "Nope") == NULL);
    CHECK(haus_schema_type(NULL, "Order") == NULL);
    size_t len = 0;
    CHECK(eq(haus_type_id(order, &len), len, "./schema#Order"));
    CHECK(haus_type_is_stream(log) == 1 && haus_type_is_stream(order) == 0);

    /* Decoding a text. */
    haus_doc *doc = NULL;
    const haus_value *v = NULL;
    const char ok[] = "{ id: -0, placed: Date(\"2026-11-09\"), lines: [{ sku: \"a\", qty: 2, extra: 1 }], pin: \"1234\" }";
    CHECK(haus_decode_text(order, S(ok), &doc, &v, &err) == HAUS_OK);
    /* The Secret is hidden: no accessor or writer sees it, one call reveals it. */
    const haus_value *pin = haus_record_get(v, S("pin"));
    CHECK(haus_kind(pin) == HAUS_SECRET && haus_len(pin) == 0);
    CHECK(haus_variant_tag(pin, &len) == NULL && haus_variant_arg(pin, 0) == NULL);
    CHECK(eq(haus_string(haus_secret_reveal(pin), &len), len, "1234"));
    CHECK(haus_secret_reveal(v) == NULL && haus_secret_reveal(NULL) == NULL);
    char *written = NULL;
    /* Refused with cannot-encode at the secret (spec §15, "Hiding"). */
    CHECK(haus_stringify(v, HAUS_COMPACT, 2, 80, &written, &len, &err) == HAUS_ERROR && code_is(&err, "cannot-encode"));
    CHECK(strstr(err.message, "1234") == NULL && strcmp(err.path, "$.pin") == 0);
    CHECK(haus_value_canonical(pin, &written, &len, &err) == HAUS_ERROR && code_is(&err, "cannot-encode"));
    CHECK(strcmp(err.path, "$") == 0);
    char digest[65];
    int equal = 0;
    CHECK(haus_value_hash(v, digest, &err) == HAUS_ERROR && code_is(&err, "cannot-encode"));
    CHECK(haus_to_haus_json(v, &written, &len, &err) == HAUS_ERROR && code_is(&err, "cannot-encode"));
    CHECK(haus_value_equals(v, v, &equal, &err) == HAUS_ERROR && code_is(&err, "cannot-encode"));
    CHECK(strcmp(err.path, "$.pin") == 0 && strstr(err.message, "first value") != NULL);
    CHECK(haus_value_compare(haus_record_get(v, S("id")), v, &equal, &err) == HAUS_ERROR && code_is(&err, "cannot-encode"));
    CHECK(strcmp(err.path, "$.pin") == 0 && strstr(err.message, "second value") != NULL);
    CHECK(canonical_is(haus_record_get(v, S("lines")), "[{qty:2,sku:\"a\"}]"));
    CHECK(canonical_is(haus_record_get(v, S("id")), "0"));
    haus_doc_free(doc);
    /* Encoding refuses the secret (spec §15, "Encoding a secret"), and
     * with HAUS_REVEAL_SECRETS writes the data in full. */
    haus_doc *with_pin = NULL;
    const haus_value *wp = NULL;
    CHECK(haus_parse(S(ok), &with_pin, &wp, &err) == HAUS_OK);
    CHECK(haus_encode(order, wp, 0, &doc, &v, &err) == HAUS_ERROR && code_is(&err, "cannot-encode"));
    CHECK(strcmp(err.path, "$.pin") == 0 && strstr(err.message, "1234") == NULL);
    CHECK(haus_encode(order, wp, 2, &doc, &v, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_encode(order, wp, HAUS_REVEAL_SECRETS, &doc, &v, &err) == HAUS_OK);
    CHECK(canonical_is(v, "{id:0,lines:[{qty:2,sku:\"a\"}],pin:\"1234\",placed:Date(\"2026-11-09\")}"));
    haus_doc_free(doc);
    haus_doc_free(with_pin);
    /* A decoded value, its secret a HAUS_SECRET value, encodes the same way. */
    haus_doc *decoded = NULL;
    const haus_value *dv = NULL;
    CHECK(haus_decode_text(order, S(ok), &decoded, &dv, &err) == HAUS_OK);
    CHECK(haus_encode(order, dv, 0, &doc, &v, &err) == HAUS_ERROR && code_is(&err, "cannot-encode") && strcmp(err.path, "$.pin") == 0);
    CHECK(haus_encode(order, dv, HAUS_REVEAL_SECRETS, &doc, &v, &err) == HAUS_OK);
    CHECK(canonical_is(v, "{id:0,lines:[{qty:2,sku:\"a\"}],pin:\"1234\",placed:Date(\"2026-11-09\")}"));
    haus_doc_free(doc);
    CHECK(haus_type_to_json(order, dv, 0, &written, &len, &err) == HAUS_ERROR && code_is(&err, "cannot-encode") && strcmp(err.path, "$.pin") == 0);
    CHECK(haus_type_to_json(order, dv, HAUS_REVEAL_SECRETS, &written, &len, &err) == HAUS_OK);
    CHECK(eq(written, len, "{\"id\":\"0\",\"placed\":\"2026-11-09\",\"lines\":[{\"sku\":\"a\",\"qty\":2}],\"pin\":\"1234\"}"));
    haus_free(written, len);
    haus_doc_free(decoded);
    CHECK(haus_decode_text(order, S("{ id: 1, placed: Date(\"2026-02-30\"), lines: [] }"), &doc, &v, &err) == HAUS_ERROR);
    CHECK(code_is(&err, "invalid-time") && strcmp(err.path, "$.placed[0]") == 0);
    CHECK(haus_decode_text(order, S("{ id: 1, placed: Date(\"2026-02-03\"), lines: [], pin: 7 }"), &doc, &v, &err) == HAUS_ERROR);
    CHECK(code_is(&err, "invalid-secret") && strcmp(err.path, "$.pin") == 0);
    CHECK(haus_decode_text(order, S("1, 2"), &doc, &v, &err) == HAUS_ERROR && code_is(&err, "not-one-value"));
    CHECK(haus_decode_text(order, S("{"), &doc, &v, &err) == HAUS_ERROR && code_is(&err, "unclosed-bracket") && err.line == 1);
    CHECK(haus_decode_text(NULL, S("1"), &doc, &v, &err) == HAUS_INVALID_ARGUMENT);
    /* A stream type: an array of the items. */
    CHECK(haus_decode_text(log, S("{ sku: \"a\", qty: 1 }, { sku: \"b\", qty: 2 },"), &doc, &v, &err) == HAUS_OK);
    CHECK(haus_kind(v) == HAUS_ARRAY && haus_len(v) == 2);
    haus_doc_free(doc);
    CHECK(haus_decode_text(log, S("{ sku: \"a\", qty: 1 }, { sku: 2, qty: 2 },"), &doc, &v, &err) == HAUS_ERROR);
    CHECK(code_is(&err, "type-mismatch") && strcmp(err.path, "$[1].sku") == 0);

    /* Decoding and encoding a value. */
    haus_doc *in = NULL;
    const haus_value *iv = NULL;
    CHECK(haus_parse(S("{ id: 7, placed: Date(\"2026-11-09\"), lines: [] }"), &in, &iv, &err) == HAUS_OK);
    CHECK(haus_decode(order, iv, &doc, &v, &err) == HAUS_OK);
    CHECK(haus_value_equals(iv, v, &(int){0}, &err) == HAUS_OK);
    haus_doc_free(doc);
    CHECK(haus_decode(log, iv, &doc, &v, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_decode(order, NULL, &doc, &v, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_encode(order, iv, 0, &doc, &v, &err) == HAUS_OK);
    CHECK(canonical_is(v, "{id:7,lines:[],placed:Date(\"2026-11-09\")}"));
    haus_doc_free(doc);
    haus_doc_free(in);

    /* Encoding a value built in code that the type doesn't accept. */
    haus_doc *b = haus_doc_new();
    const haus_value *id = NULL, *sku = NULL, *qty = NULL, *line = NULL, *lines = NULL, *date_s = NULL, *date = NULL, *o = NULL;
    haus_new_number(b, S("1"), &id, &err);
    haus_new_string(b, S("a"), &sku, &err);
    haus_new_number(b, S("300"), &qty, &err);
    haus_field lf[] = {{S("sku"), sku}, {S("qty"), qty}};
    haus_new_record(b, lf, 2, &line, &err);
    haus_new_array(b, &line, 1, &lines, &err);
    haus_new_string(b, S("2026-11-09"), &date_s, &err);
    haus_new_variant(b, S("Date"), &date_s, 1, &date, &err);
    haus_field of[] = {{S("id"), id}, {S("placed"), date}, {S("lines"), lines}};
    CHECK(haus_new_record(b, of, 3, &o, &err) == HAUS_OK);
    CHECK(haus_encode(order, o, 0, &doc, &v, &err) == HAUS_ERROR);
    CHECK(code_is(&err, "cannot-encode") && strcmp(err.path, "$.lines[0].qty") == 0);
    CHECK(haus_encode(log, o, 0, &doc, &v, &err) == HAUS_INVALID_ARGUMENT);

    /* Schema-based JSON. */
    char *out = NULL;
    CHECK(haus_type_to_json(order, o, 0, &out, &len, &err) == HAUS_ERROR && code_is(&err, "out-of-range"));
    haus_doc *p = NULL;
    const haus_value *pv = NULL;
    CHECK(haus_parse(S("{ id: 1, placed: Date(\"2026-11-09\"), lines: [{ sku: \"a\", qty: 3 }] }"), &p, &pv, &err) == HAUS_OK);
    CHECK(haus_type_to_json(order, pv, 0, &out, &len, &err) == HAUS_OK);
    CHECK(eq(out, len, "{\"id\":\"1\",\"placed\":\"2026-11-09\",\"lines\":[{\"sku\":\"a\",\"qty\":3}]}"));
    CHECK(haus_type_from_json(order, out, len, &doc, &v, &err) == HAUS_OK);
    int same = 0;
    CHECK(haus_value_equals(pv, v, &same, &err) == HAUS_OK && same == 1);
    haus_free(out, len);
    haus_doc_free(doc);
    CHECK(haus_type_from_json(order, S("{\"id\": 1}"), &doc, &v, &err) == HAUS_ERROR);
    CHECK(err.path[0] == '$');
    CHECK(haus_type_from_json(log, S("[]"), &doc, &v, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_type_to_json(log, pv, 0, &out, &len, &err) == HAUS_INVALID_ARGUMENT);
    haus_doc_free(p);
    haus_doc_free(b);

    /* Checking: the hints and the errors. */
    haus_issues *issues = NULL;
    CHECK(haus_check_text(order, S("{ id: 1, placed: Date(\"2026-11-09\"), note: \"x\", lines: [{ sku: \"a\", qty: 1, color: 1 }, { sku: 1, qty: 1 }] }"),
                          &issues, &err) == HAUS_OK);
    CHECK(haus_issues_count(issues) == 3);
    haus_issue is;
    CHECK(haus_issues_get(issues, 0, &is) == HAUS_OK && !is.is_error && strcmp(is.code, "deprecated") == 0 && eq(is.path, is.path_len, "$.note"));
    CHECK(haus_issues_get(issues, 1, &is) == HAUS_OK && strcmp(is.code, "unlisted-field") == 0 && eq(is.path, is.path_len, "$.lines[0].color"));
    CHECK(haus_issues_get(issues, 2, &is) == HAUS_OK && is.is_error && strcmp(is.code, "type-mismatch") == 0);
    CHECK(eq(is.path, is.path_len, "$.lines[1].sku") && is.message_len > 0);
    CHECK(haus_issues_get(issues, 3, &is) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_issues_stopped(issues) == 0 && haus_issues_hints_left_out(issues) == 0);
    CHECK(haus_issues_hints_left_out(NULL) == 0);
    haus_issues_free(issues);
    /* Every error; nothing inside a Secret but "invalid-secret" at it. */
    static const char many[] = "{ id: \"1\", lines: [{ sku: 1, qty: 300 }, { sku: \"b\", qty: 1 }, 2], pin: 5, zz: 1 }";
    CHECK(haus_check_text(order, S(many), &issues, &err) == HAUS_OK);
    static const char *const want[][2] = {
        {"missing-field", "$"}, {"type-mismatch", "$.id"}, {"type-mismatch", "$.lines[0].sku"},
        {"out-of-range", "$.lines[0].qty"}, {"type-mismatch", "$.lines[2]"}, {"invalid-secret", "$.pin"}, {"unknown-field", "$.zz"},
    };
    CHECK(haus_issues_count(issues) == 7);
    for (size_t i = 0; i < 7; i++) {
        CHECK(haus_issues_get(issues, i, &is) == HAUS_OK && is.is_error && strcmp(is.code, want[i][0]) == 0 && eq(is.path, is.path_len, want[i][1]));
    }
    haus_issues_free(issues);
    /* Stopping at the first error. */
    CHECK(haus_check_text_first(order, S(many), &issues, &err) == HAUS_OK);
    CHECK(haus_issues_count(issues) == 1 && haus_issues_get(issues, 0, &is) == HAUS_OK && strcmp(is.code, "missing-field") == 0);
    haus_issues_free(issues);
    /* The cap: HAUS_CHECK_MAX_ERRORS errors in one value, and it says so. */
    {
        char big[4096];
        size_t n = 0;
        n += (size_t)snprintf(big + n, sizeof big - n, "{ id: 1, placed: Date(\"2026-11-09\"), lines: [");
        for (int i = 0; i < 250; i++) n += (size_t)snprintf(big + n, sizeof big - n, "1, ");
        n += (size_t)snprintf(big + n, sizeof big - n, "] }");
        CHECK(haus_check_text(order, big, n, &issues, &err) == HAUS_OK);
        CHECK(haus_issues_count(issues) == HAUS_CHECK_MAX_ERRORS && haus_issues_stopped(issues) == 1);
        haus_issues_free(issues);
    }
    CHECK(haus_check_text(order, S("{ id: 1"), &issues, &err) == HAUS_OK);
    CHECK(haus_issues_count(issues) == 1 && haus_issues_get(issues, 0, &is) == HAUS_OK && is.line == 1 && strcmp(is.code, "unclosed-bracket") == 0);
    haus_issues_free(issues);
    CHECK(haus_check_text(NULL, S("1"), &issues, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_issues_count(NULL) == 0);

    /* Typed streams. */
    haus_stream *st = NULL;
    CHECK(haus_typed_stream_new(order, 0, NULL, &st, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_typed_stream_new(log, 1, NULL, &st, &err) == HAUS_OK);
    CHECK(haus_stream_push(st, S("{ sku: \"a\", qty: 1 }, { sku: \"b\", qty: 2 }"), &doc, &err) == HAUS_OK);
    haus_doc_free(doc);
    CHECK(haus_stream_end(st, &doc, &err) == HAUS_ERROR && code_is(&err, "stream-truncated"));
    haus_stream_free(st);
    CHECK(haus_typed_stream_new(log, 0, NULL, &st, &err) == HAUS_OK);
    CHECK(haus_stream_push(st, S("{ sku: \"a\", qty: 1 }, { sku: \"b\""), &doc, &err) == HAUS_OK);
    CHECK(haus_doc_count(doc) == 1 && canonical_is(haus_doc_value(doc, 0), "{qty:1,sku:\"a\"}"));
    haus_doc_free(doc);
    CHECK(haus_stream_push(st, S(", qty: 2 }, { sku: \"c\", qty: 3 }"), &doc, &err) == HAUS_OK);
    CHECK(haus_doc_count(doc) == 1);
    haus_doc_free(doc);
    CHECK(haus_stream_end(st, &doc, &err) == HAUS_OK && haus_doc_count(doc) == 1);
    haus_doc_free(doc);
    CHECK(haus_stream_push(st, S("1,"), &doc, &err) == HAUS_INVALID_ARGUMENT);
    haus_stream_free(st);
    CHECK(haus_typed_stream_new(log, 0, NULL, &st, &err) == HAUS_OK);
    /* The item before an error first, then the error. */
    CHECK(haus_stream_push(st, S("{ sku: \"a\", qty: 1 }, { sku: \"b\", qty: 256 },"), &doc, &err) == HAUS_OK);
    CHECK(haus_doc_count(doc) == 1);
    haus_doc_free(doc);
    CHECK(haus_stream_push(st, S("1,"), &doc, &err) == HAUS_ERROR);
    CHECK(code_is(&err, "out-of-range") && strcmp(err.path, "$[1].qty") == 0);
    CHECK(haus_stream_push(st, S("1,"), &doc, &err) == HAUS_INVALID_ARGUMENT);
    haus_stream_free(st);

    haus_schema_free(schema);
    haus_schema_free(NULL);

    /* Mistakes in schema files. */
    CHECK(haus_schema_load(S("type A = B"), &schema, &err) == HAUS_SCHEMA_ERROR && code_is(&err, "unknown-type"));
    CHECK(err.line == 1 && err.column == 10);
    CHECK(haus_schema_load(S("import ./other (A)\ntype B = A"), &schema, &err) == HAUS_SCHEMA_ERROR && code_is(&err, "import-unavailable"));
    CHECK(haus_schema_load(S("type A = Int"), NULL, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_schema_load(NULL, 4, &schema, &err) == HAUS_INVALID_ARGUMENT);

    /* The one-call forms. */
    CHECK(haus_check(order_schema, sizeof order_schema - 1, "Order", S("{ id: 1, placed: Date(\"2026-11-09\"), lines: [] }"), &err) == HAUS_OK);
    CHECK(haus_check(order_schema, sizeof order_schema - 1, "Box", S("1"), &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_check(order_schema, sizeof order_schema - 1, NULL, S("1"), &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_to_json(order_schema, sizeof order_schema - 1, "Log", S("1"), 0, &out, &len, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_from_json(S("type A = Int"), "A", S("\"x\""), 0, &out, &len, &err) == HAUS_ERROR);
}

static void test_plain_stream(void) {
    haus_error err;
    haus_stream *st = NULL;
    haus_doc *doc = NULL;
    CHECK(haus_stream_new(1, NULL, &st, &err) == HAUS_OK);
    CHECK(haus_stream_push(st, S("1, [2"), &doc, &err) == HAUS_OK && haus_doc_count(doc) == 1);
    haus_doc_free(doc);
    CHECK(haus_stream_push(st, S("], 3"), &doc, &err) == HAUS_OK && haus_doc_count(doc) == 1);
    haus_doc_free(doc);
    /* Strict: the last value needs its comma. */
    CHECK(haus_stream_end(st, &doc, &err) == HAUS_ERROR && code_is(&err, "stream-truncated"));
    CHECK(haus_stream_end(st, &doc, &err) == HAUS_INVALID_ARGUMENT);
    haus_stream_free(st);
    CHECK(haus_stream_new(0, NULL, &st, &err) == HAUS_OK);
    CHECK(haus_stream_push(st, S("1, 2"), &doc, &err) == HAUS_OK);
    haus_doc_free(doc);
    CHECK(haus_stream_end(st, &doc, &err) == HAUS_OK && haus_doc_count(doc) == 1);
    haus_doc_free(doc);
    haus_stream_free(st);
    CHECK(haus_stream_new(0, NULL, &st, &err) == HAUS_OK);
    CHECK(haus_stream_push(st, S("1 2,"), &doc, &err) == HAUS_ERROR && code_is(&err, "missing-comma"));
    CHECK(haus_stream_push(st, NULL, 0, NULL, &err) == HAUS_INVALID_ARGUMENT);
    haus_stream_free(st);
    CHECK(haus_stream_new(0, NULL, NULL, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_stream_push(NULL, S("1"), &doc, &err) == HAUS_INVALID_ARGUMENT);
    haus_stream_free(NULL);
}

/* The program's limits, for reading, building, encoding and streams. */
static void test_limits(void) {
    haus_error err;
    haus_doc *doc = NULL;
    haus_stream *st = NULL;
    const haus_value *v = NULL;
    haus_limits l;
    haus_limits_default(&l);
    CHECK(l.max_text_length == 16777216 && l.max_depth == 256 && l.max_number_length == 1000 && l.max_exponent == 6144);

    l.max_text_length = 5;
    CHECK(haus_parse_all_limits(S("[1,2]"), &l, &doc, &err) == HAUS_OK);
    haus_doc_free(doc);
    CHECK(haus_parse_all_limits(S("[1, 2]"), &l, &doc, &err) == HAUS_ERROR && code_is(&err, "text-too-long") && err.line == 1 && err.column == 1);
    CHECK(haus_stream_new(0, &l, &st, &err) == HAUS_OK);
    CHECK(haus_stream_push(st, S("12345, 12345,"), &doc, &err) == HAUS_OK && haus_doc_count(doc) == 1);
    haus_doc_free(doc);
    CHECK(haus_stream_push(st, S(""), &doc, &err) == HAUS_ERROR && code_is(&err, "text-too-long"));
    haus_stream_free(st);
    CHECK(haus_doc_new_limits(&l, &doc, &err) == HAUS_OK);
    CHECK(haus_new_string(doc, S("ab"), &v, &err) == HAUS_ERROR && code_is(&err, "text-too-long"));
    CHECK(haus_new_string(doc, S("a"), &v, &err) == HAUS_OK);
    haus_doc_free(doc);

    /* A value built with larger limits is written; and read back with them. */
    haus_limits_default(&l);
    l.max_number_length = 2000;
    char digits[1500];
    memset(digits, '7', sizeof digits);
    CHECK(haus_doc_new_limits(&l, &doc, &err) == HAUS_OK);
    CHECK(haus_new_number(doc, digits, sizeof digits, &v, &err) == HAUS_OK);
    char *out = NULL;
    size_t len = 0;
    CHECK(haus_stringify(v, HAUS_PRETTY, 2, 80, &out, &len, &err) == HAUS_OK && len == sizeof digits);
    haus_doc *back = NULL;
    CHECK(haus_parse_all(out, len, &back, &err) == HAUS_ERROR && code_is(&err, "number-too-long"));
    CHECK(haus_parse_all_limits(out, len, &l, &back, &err) == HAUS_OK);
    haus_doc_free(back);
    haus_free(out, len);
    haus_schema *schema = NULL;
    CHECK(haus_schema_load(S("type N = Int"), &schema, &err) == HAUS_OK);
    const haus_type *n = haus_schema_type(schema, "N");
    CHECK(haus_encode(n, v, 0, &back, &v, &err) == HAUS_ERROR);
    CHECK(haus_encode_limits(n, v, 0, &l, &back, &v, &err) == HAUS_OK);
    haus_doc_free(back);
    haus_doc_free(doc);
    haus_schema_free(schema);

    /* Limits this binding can't keep, and members of a later version. */
    l.max_depth = 257;
    CHECK(haus_doc_new_limits(&l, &doc, &err) == HAUS_ERROR && code_is(&err, "unsupported-depth"));
    CHECK(haus_parse_all_limits(S("1"), &l, &doc, &err) == HAUS_ERROR && code_is(&err, "unsupported-depth"));
    CHECK(haus_stream_new(0, &l, &st, &err) == HAUS_ERROR && code_is(&err, "unsupported-depth"));
    haus_limits_default(&l);
    l.reserved[3] = 1;
    CHECK(haus_doc_new_limits(&l, &doc, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_doc_new_limits(NULL, &doc, &err) == HAUS_OK);
    haus_doc_free(doc);
}

/* The default text limit holds for a text given whole. */
static void test_text_limit(void) {
    haus_error err;
    haus_doc *doc = NULL;
    const haus_value *v = NULL;
    size_t n = 16777217;
    char *text = malloc(n);
    CHECK(text != NULL);
    if (text == NULL) return;
    memset(text, ' ', n);
    text[0] = '1';
    CHECK(haus_parse(text, n - 1, &doc, &v, &err) == HAUS_OK);
    haus_doc_free(doc);
    CHECK(haus_parse(text, n, &doc, &v, &err) == HAUS_ERROR && code_is(&err, "text-too-long"));
    CHECK(haus_parse_all(text, n, &doc, &err) == HAUS_ERROR && code_is(&err, "text-too-long"));
    free(text);
}

/* A sink that keeps what it is given, and stops after some pieces. */
typedef struct kept {
    char bytes[20000];
    size_t len;
    int pieces;
    int most;
} kept;

static int keep(void *context, const char *bytes, size_t len) {
    kept *k = context;
    if (k->most > 0 && k->pieces == k->most) return 1;
    k->pieces++;
    if (len == 0 || k->len + len > sizeof k->bytes) return 1;
    memcpy(k->bytes + k->len, bytes, len);
    k->len += len;
    return 0;
}

static void test_sinks(void) {
    haus_error err;
    static kept k;
    CHECK(haus_canonical_to(S("[1, 0x10], { b: 1, a: 2 }"), keep, &k, &err) == HAUS_OK && eq(k.bytes, k.len, "[1,16]\n{a:2,b:1}\n"));
    memset(&k, 0, sizeof k);
    CHECK(haus_format_to(S("[1,2] // c"), HAUS_PRETTY, 2, 80, keep, &k, &err) == HAUS_OK && eq(k.bytes, k.len, "[1, 2] // c\n"));
    memset(&k, 0, sizeof k);
    CHECK(haus_format_to(S("[1 2]"), HAUS_PRETTY, 2, 80, keep, &k, &err) == HAUS_ERROR && code_is(&err, "missing-comma") && k.len == 0);
    CHECK(haus_format_to(S("1"), HAUS_PRETTY, 17, 80, keep, &k, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_format_to(S("1"), HAUS_PRETTY, 2, 80, NULL, NULL, &err) == HAUS_INVALID_ARGUMENT);

    /* An array longer than one piece: the same text as in one. */
    haus_doc *doc = haus_doc_new();
    const haus_value *items[2000];
    const haus_value *one = NULL, *v = NULL;
    CHECK(haus_new_string(doc, S("abc"), &one, &err) == HAUS_OK);
    for (size_t i = 0; i < 2000; i++) items[i] = one;
    CHECK(haus_new_array(doc, items, 2000, &v, &err) == HAUS_OK);
    for (int layout = HAUS_PRETTY; layout <= HAUS_MINIMISED; layout++) {
        char *out = NULL;
        size_t len = 0;
        memset(&k, 0, sizeof k);
        CHECK(haus_stringify(v, layout, 2, 80, &out, &len, &err) == HAUS_OK);
        CHECK(haus_stringify_to(v, layout, 2, 80, keep, &k, &err) == HAUS_OK);
        CHECK(k.pieces > 1 && k.len == len && memcmp(k.bytes, out, len) == 0);
        haus_free(out, len);
        memset(&k, 0, sizeof k);
        k.most = 1;
        CHECK(haus_stringify_to(v, layout, 2, 80, keep, &k, &err) == HAUS_STOPPED && k.pieces == 1 && err.code[0] == 0);
    }
    memset(&k, 0, sizeof k);
    CHECK(haus_value_canonical_to(v, keep, &k, &err) == HAUS_OK && k.len == 12001);
    haus_doc_free(doc);

    memset(&k, 0, sizeof k);
    CHECK(haus_parse_all(S("1, A"), &doc, &err) == HAUS_OK);
    CHECK(haus_stringify_doc_to(doc, HAUS_COMPACT | HAUS_STREAM, 2, 80, keep, &k, &err) == HAUS_OK && eq(k.bytes, k.len, "1,\nA,\n"));
    haus_doc_free(doc);
}

/* A HAUS_SECRET value, wherever the program puts it, is written only with
 * the flag, and never shown in a message. */
static void test_misplaced_secret(void) {
    haus_error err;
    haus_schema *schema = NULL;
    haus_doc *doc = NULL, *built = haus_doc_new(), *enc = NULL;
    const haus_value *v = NULL, *r = NULL, *e = NULL;
    char *out = NULL;
    size_t len = 0;
    CHECK(haus_schema_load(S("type In = { pin: Secret Int }\ntype Out = { a: String }\ntype Num = { a: Int8 }"), &schema, &err) == HAUS_OK);
    CHECK(haus_decode_text(haus_schema_type(schema, "In"), S("{ pin: 123456 }"), &doc, &v, &err) == HAUS_OK);
    haus_field f = { "a", 1, haus_record_get(v, S("pin")) };
    CHECK(haus_new_record(built, &f, 1, &r, &err) == HAUS_OK);
    const haus_type *num = haus_schema_type(schema, "Num");
    CHECK(haus_encode(num, r, 0, &enc, &e, &err) == HAUS_ERROR && code_is(&err, "cannot-encode") && strcmp(err.path, "$.a") == 0);
    CHECK(strstr(err.message, "123456") == NULL);
    CHECK(haus_type_to_json(num, r, 0, &out, &len, &err) == HAUS_ERROR && code_is(&err, "cannot-encode") && strcmp(err.path, "$.a") == 0);
    /* With the flag it doesn't fit its place: still not shown. */
    CHECK(haus_encode(num, r, HAUS_REVEAL_SECRETS, &enc, &e, &err) == HAUS_ERROR && code_is(&err, "cannot-encode"));
    CHECK(strstr(err.message, "123456") == NULL);
    CHECK(haus_type_to_json(num, r, HAUS_REVEAL_SECRETS, &out, &len, &err) == HAUS_ERROR && strstr(err.message, "123456") == NULL);
    /* A place that would take it. */
    haus_doc_free(doc);
    haus_doc_free(built);
    haus_schema_free(schema);
    CHECK(haus_schema_load(S("type In = Secret String\ntype Out = { a: String }"), &schema, &err) == HAUS_OK);
    CHECK(haus_decode_text(haus_schema_type(schema, "In"), S("\"hunter2\""), &doc, &v, &err) == HAUS_OK);
    built = haus_doc_new();
    f.value = v;
    CHECK(haus_new_record(built, &f, 1, &r, &err) == HAUS_OK);
    CHECK(haus_encode(haus_schema_type(schema, "Out"), r, 0, &enc, &e, &err) == HAUS_ERROR && strcmp(err.path, "$.a") == 0);
    CHECK(haus_encode(haus_schema_type(schema, "Out"), r, HAUS_REVEAL_SECRETS, &enc, &e, &err) == HAUS_OK && canonical_is(e, "{a:\"hunter2\"}"));
    haus_doc_free(enc);
    haus_doc_free(built);
    haus_doc_free(doc);
    haus_schema_free(schema);
}

/* `v`, of the type `t`, is refused at the secret at `path`, and nothing of
 * the error shows it. */
static void refused(const haus_type *t, const haus_value *v, const char *path) {
    haus_error err;
    haus_doc *enc = NULL;
    const haus_value *e = NULL;
    char *out = NULL, *json = NULL;
    size_t len = 0;
    for (int how = 0; how < 2; how++) {
        int status = how == 0 ? haus_encode(t, v, 0, &enc, &e, &err) : haus_type_to_json(t, v, 0, &out, &len, &err);
        CHECK(status == HAUS_ERROR && code_is(&err, "cannot-encode") && strcmp(err.path, path) == 0);
        CHECK(strstr(err.message, "hunter2") == NULL);
        CHECK(haus_error_json(&err, &json, &len) == HAUS_OK && !has(json, len, "hunter2"));
        haus_free(json, len);
    }
}

/* A plain value where the type has a Secret is refused as a HAUS_SECRET is. */
static void test_plain_secret(void) {
    static const char *const cases[][3] = {
        {"Field", "{ n: 1, k: \"hunter2\" }", "$.k"},
        {"List", "[\"hunter2\"]", "$[0]"},
        {"Keys", "{ a: \"hunter2\" }", "$.a"},
        {"Perhaps", "Some(\"hunter2\")", "$[0]"},
        {"Args", "Pair(1, \"hunter2\")", "$[1]"},
        {"Args", "Login { k: \"hunter2\" }", "$.k"},
        {"Tree", "{ kids: [{ kids: [] }, { k: \"hunter2\", kids: [] }] }", "$.kids[1].k"},
        {"Twice", "\"hunter2\"", "$"},
        {"Inner", "{ i: { hunter2: \"hunter2\" } }", "$.i"},
        /* Not what the type takes: still only refused. */
        {"Wrong", "{ k: \"hunter2\" }", "$.k"},
    };
    haus_error err;
    haus_schema *schema = NULL;
    haus_doc *doc = NULL, *hidden = NULL, *built = NULL;
    const haus_value *v = NULL, *secret = NULL;
    CHECK(haus_schema_load(S("type Field = { n: Int, k: Secret String }\n"
                             "type List = Array (Secret String)\n"
                             "type Keys = Map (Secret String)\n"
                             "type Perhaps = Maybe (Secret String)\n"
                             "type Args = < Pair Int (Secret String) | Login { k: Secret String } >\n"
                             "type Tree = { k?: Secret String, kids: Array Tree }\n"
                             "type Name = Secret String\n"
                             "type Twice = Secret Name\n"
                             "type Inner = { i: Secret (Map (Secret String)) }\n"
                             "type Wrong = { k: Secret Int }"),
                           &schema, &err) == HAUS_OK);
    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        CHECK(haus_parse(cases[i][1], strlen(cases[i][1]), &doc, &v, &err) == HAUS_OK);
        refused(haus_schema_type(schema, cases[i][0]), v, cases[i][2]);
        haus_doc_free(doc);
    }
    /* A HAUS_SECRET in a plain value where the type has a Secret: its keys
     * are part of that. */
    CHECK(haus_decode_text(haus_schema_type(schema, "Name"), S("\"hunter2\""), &hidden, &secret, &err) == HAUS_OK);
    built = haus_doc_new();
    haus_field key = {S("hunter2"), secret};
    CHECK(haus_new_record(built, &key, 1, &v, &err) == HAUS_OK);
    haus_field inner = {S("i"), v};
    CHECK(haus_new_record(built, &inner, 1, &v, &err) == HAUS_OK);
    refused(haus_schema_type(schema, "Inner"), v, "$.i");
    haus_doc_free(built);
    haus_doc_free(hidden);
    haus_schema_free(schema);
}

/* A path longer than haus_error holds, from an encoder too. */
static void test_long_path(void) {
    haus_error err;
    haus_schema *schema = NULL;
    haus_doc *doc = haus_doc_new(), *enc = NULL;
    const haus_value *one = NULL, *v = NULL, *e = NULL;
    char key[600];
    char *path = NULL;
    size_t len = 0;
    memset(key, 'k', sizeof key);
    CHECK(haus_schema_load(S("type M = Map String"), &schema, &err) == HAUS_OK);
    CHECK(haus_new_number(doc, S("1"), &one, &err) == HAUS_OK);
    haus_field f = { key, sizeof key, one };
    CHECK(haus_new_record(doc, &f, 1, &v, &err) == HAUS_OK);
    CHECK(haus_encode(haus_schema_type(schema, "M"), v, 0, &enc, &e, &err) == HAUS_ERROR && strlen(err.path) == 255);
    CHECK(haus_last_path(&path, &len) == HAUS_OK && len == 602 && memcmp(path + 2, key, sizeof key) == 0);
    haus_free(path, len);
    CHECK(haus_last_path(&path, &len) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_encode(haus_schema_type(schema, "M"), v, 0, &enc, &e, &err) == HAUS_ERROR);
    CHECK(haus_last_path(NULL, NULL) == HAUS_OK);
    CHECK(haus_last_path(&path, &len) == HAUS_INVALID_ARGUMENT);
    haus_doc_free(doc);
    haus_schema_free(schema);
}

/* The warnings kept, and how many are not. */
static void test_warnings_left_out(void) {
    haus_error err;
    haus_schema *schema = NULL;
    static char text[8192];
    size_t len = 0;
    for (int i = 0; i < 230; i++) len += (size_t)snprintf(text + len, sizeof text - len, "@later type T%d = Int\n", i);
    CHECK(haus_schema_load(text, len, &schema, &err) == HAUS_OK);
    CHECK(haus_schema_warning_count(schema) == 200 && haus_schema_warnings_left_out(schema) == 30);
    CHECK(haus_schema_warning(schema, 199, &err) == HAUS_OK && err.line == 200 && err.column == 1);
    haus_schema_free(schema);
    CHECK(haus_schema_warnings_left_out(NULL) == 0);
}

static void test_build(const char *extensions, const char *examples, const char *tests) {
    haus_error err;
    haus_schema *schema = NULL;
    char entry[1024];
    snprintf(entry, sizeof entry, "%s/order.schema.haus", examples);
    /* The official packages it imports are built in. */
    CHECK(haus_schema_build(entry, NULL, &schema, &err) == HAUS_OK);
    haus_schema_free(schema);
    /* Copies of them given, byte for byte the same: the same packages. */
    const char *folders[] = {extensions};
    haus_build_options options = {0};
    options.folders = folders;
    options.folders_len = 1;
    int built = haus_schema_build(entry, &options, &schema, &err);
    CHECK(built == HAUS_OK);
    if (built != HAUS_OK) fprintf(stderr, "  %s %s\n", err.code, err.message);
    const haus_type *root = haus_schema_type(schema, "Root");
    size_t len = 0;
    CHECK(eq(haus_type_id(root, &len), len, "./order#Root"));
    CHECK(haus_schema_type(schema, "Money") == NULL); /* imported */
    char data[1024];
    snprintf(data, sizeof data, "%s/order.haus", examples);
    FILE *f = fopen(data, "rb");
    CHECK(f != NULL);
    if (f) {
        char text[4096];
        size_t n = fread(text, 1, sizeof text, f);
        fclose(f);
        haus_doc *doc = NULL;
        const haus_value *v = NULL;
        CHECK(haus_decode_text(root, text, n, &doc, &v, &err) == HAUS_OK);
        const haus_value *total = haus_record_get(v, S("total"));
        CHECK(eq(haus_number(haus_variant_arg(total, 0), &len), len, "44.40"));
        haus_doc_free(doc);
    }
    haus_schema_free(schema);

    /* A package given as files in memory. */
    static const char manifest[] = "{ name: \"@acme/units\", version: \"2.1.0\" }";
    static const char units[] = "type Meters = closed < Meters Float64 >";
    haus_package_file files[] = {
        {"package.haus", (const uint8_t *)manifest, sizeof manifest - 1},
        {"schema.haus", (const uint8_t *)units, sizeof units - 1},
    };
    haus_package_tree tree = {"@acme/units (embedded)", files, 2};
    haus_build_options with_tree = {0};
    with_tree.trees = &tree;
    with_tree.trees_len = 1;
    with_tree.root = examples;
    char app[1024];
    snprintf(app, sizeof app, "%s/c_api_app.schema.haus", tests);
    /* The entry is outside the root given: import-outside-root or a schema error. */
    CHECK(haus_schema_build(app, &with_tree, &schema, &err) == HAUS_SCHEMA_ERROR);
    with_tree.root = NULL;
    CHECK(haus_schema_build(app, &with_tree, &schema, &err) == HAUS_OK);
    const haus_type *t = haus_schema_type(schema, "Run");
    haus_doc *doc = NULL;
    const haus_value *v = NULL;
    CHECK(haus_decode_text(t, S("{ distance: Meters(5) }"), &doc, &v, &err) == HAUS_OK);
    haus_doc_free(doc);
    haus_schema_free(schema);
    haus_package_tree bad = {"broken", files, 1}; /* no schema.haus */
    with_tree.trees = &bad;
    CHECK(haus_schema_build(app, &with_tree, &schema, &err) == HAUS_SCHEMA_ERROR);
    haus_package_file null_name[] = {{NULL, (const uint8_t *)manifest, 1}};
    haus_package_tree bad_arg = {"x", null_name, 1};
    with_tree.trees = &bad_arg;
    CHECK(haus_schema_build(app, &with_tree, &schema, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_schema_build(NULL, NULL, &schema, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_schema_build(app, NULL, NULL, &err) == HAUS_INVALID_ARGUMENT);
    const char *null_folder[] = {NULL};
    haus_build_options bad_folders = {0};
    bad_folders.folders = null_folder;
    bad_folders.folders_len = 1;
    CHECK(haus_schema_build(app, &bad_folders, &schema, &err) == HAUS_INVALID_ARGUMENT);
    CHECK(haus_schema_build("no/such/file.schema.haus", NULL, &schema, &err) == HAUS_SCHEMA_ERROR && code_is(&err, "import-not-found"));
}

static void test_rules(const char *examples, const char *tests) {
    haus_error err;
    haus_schema *schema = NULL;
    haus_doc *doc = NULL;
    const haus_value *v = NULL;
    char app[1024];
    snprintf(app, sizeof app, "%s/c_api_app.schema.haus", tests);
    /* A package given as a value, whose schema gives Meters a rule. */
    static const char manifest[] = "{ name: \"@acme/units\", version: \"2.1.0\" }";
    static const char units[] =
        "type Meters = closed < Meters Float64 >\n"
        "  by \"a distance\"\n"
        "  where Meters(x): x >= 0 otherwise \"a distance is not negative\"\n"
        "  ok  Meters(5)\n"
        "  bad Meters(-5)";
    haus_package_value value = {manifest, sizeof manifest - 1, units, sizeof units - 1};
    haus_build_options options = {0};
    options.values = &value;
    options.values_len = 1;
    CHECK(haus_schema_build(app, &options, &schema, &err) == HAUS_OK);
    const haus_type *run = haus_schema_type(schema, "Run");
    CHECK(haus_decode_text(run, S("{ distance: Meters(5) }"), &doc, &v, &err) == HAUS_OK);
    haus_doc_free(doc);
    /* The rule is checked on every value of the type: rule-rejected, with
     * its place, the type's id and the rule's message. */
    CHECK(haus_decode_text(run, S("{ distance: Meters(-5) }"), &doc, &v, &err) == HAUS_ERROR && code_is(&err, "rule-rejected"));
    CHECK(strcmp(err.path, "$.distance") == 0 && strcmp(err.type_id, "@acme/units@2#Meters") == 0);
    CHECK(strcmp(err.message, "a distance is not negative") == 0);
    char *json = NULL;
    size_t json_len = 0;
    CHECK(haus_error_json(&err, &json, &json_len) == HAUS_OK);
    CHECK(json != NULL && has(json, json_len, "\"path\":\"$.distance\",\"type\":\"@acme/units@2#Meters\",\"docs\""));
    haus_free(json, json_len);
    /* The check-only mode checks it too, with the type. */
    haus_issues *issues = NULL;
    CHECK(haus_check_text(run, S("{ distance: Meters(-5) }"), &issues, &err) == HAUS_OK);
    haus_issue issue;
    CHECK(haus_issues_count(issues) == 1 && haus_issues_get(issues, 0, &issue) == HAUS_OK);
    CHECK(strcmp(issue.code, "rule-rejected") == 0 && eq(issue.type_id, issue.type_len, "@acme/units@2#Meters"));
    haus_issues_free(issues);
    haus_schema_free(schema);
    /* A manifest with the rules field of packages 0.2: package-manifest. */
    static const char listed[] = "{ name: \"@acme/units\", version: \"2.1.0\", rules: { \"Meters\": \"positive\" } }";
    haus_package_value old = {listed, sizeof listed - 1, units, sizeof units - 1};
    options.values = &old;
    CHECK(haus_schema_build(app, &options, &schema, &err) == HAUS_SCHEMA_ERROR && code_is(&err, "package-manifest"));
    /* The official packages' rules are in their built-in schemas. */
    char entry[1024];
    snprintf(entry, sizeof entry, "%s/order.schema.haus", examples);
    CHECK(haus_schema_build(entry, NULL, &schema, &err) == HAUS_OK);
    CHECK(haus_decode_text(haus_schema_type(schema, "Root"), S("{ id: 7, customer: UserId(\"u\"), placed: Date(\"2026-11-09\"), total: Money(1, Eur), deliverTo: LatLng(0, 0), status: Pending }"), &doc, &v, &err) == HAUS_ERROR);
    CHECK(code_is(&err, "rule-rejected") && strcmp(err.type_id, "@haus-fmt/money@1#Currency") == 0 && strcmp(err.path, "$.total[1]") == 0);
    haus_schema_free(schema);
    /* The standard modules: std/uuid's rule, and std/time's types, built
     * in, with invalid-time at the string. */
    static const char std_schema[] = "import std/uuid (Uuid)\nimport std/time (Date)\ntype T = { id: Uuid, on: Date }";
    CHECK(haus_schema_load(S(std_schema), &schema, &err) == HAUS_OK);
    const haus_type *t = haus_schema_type(schema, "T");
    CHECK(haus_decode_text(t, S("{ id: Uuid(\"0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57\"), on: Date(\"2024-02-29\") }"), &doc, &v, &err) == HAUS_OK);
    haus_doc_free(doc);
    CHECK(haus_decode_text(t, S("{ id: Uuid(\"X\"), on: Date(\"2024-02-29\") }"), &doc, &v, &err) == HAUS_ERROR);
    CHECK(code_is(&err, "rule-rejected") && strcmp(err.type_id, "std/uuid#Uuid") == 0 && strcmp(err.path, "$.id") == 0);
    CHECK(haus_decode_text(t, S("{ id: Uuid(\"0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57\"), on: Date(\"2026-02-29\") }"), &doc, &v, &err) == HAUS_ERROR);
    CHECK(code_is(&err, "invalid-time") && strcmp(err.path, "$.on[0]") == 0 && err.type_id[0] == 0);
    haus_schema_free(schema);
}

int main(int argc, char **argv) {
    if (argc < 4) {
        fprintf(stderr, "usage: c_api_test EXTENSIONS_DIR EXAMPLES_DIR TEST_DIR\n");
        return 2;
    }
    test_text_functions();
    test_parse_and_read();
    test_build_and_write();
    test_schema();
    test_plain_stream();
    test_limits();
    test_text_limit();
    test_sinks();
    test_misplaced_secret();
    test_plain_secret();
    test_long_path();
    test_warnings_left_out();
    test_build(argv[1], argv[2], argv[3]);
    test_rules(argv[2], argv[3]);
    printf("C ABI from C: %d checks, %d failed\n", checks, failures);
    return failures == 0 ? 0 : 1;
}
