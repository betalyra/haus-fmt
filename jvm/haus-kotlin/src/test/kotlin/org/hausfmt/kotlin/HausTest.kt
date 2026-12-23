package org.hausfmt.kotlin

import java.math.BigDecimal
import java.math.BigInteger
import java.time.LocalDate
import java.time.YearMonth
import java.util.UUID
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotEquals
import kotlin.test.assertNull
import org.hausfmt.Decimal
import org.hausfmt.ErrorCode
import org.hausfmt.FormatOptions
import org.hausfmt.HausException
import org.hausfmt.Layout
import org.hausfmt.Schema
import org.hausfmt.StdTime
import org.hausfmt.Value

class HausTest {
    private val order = """{ id: 7, total: Money(44.40, EUR), status: Shipped { tracking: "DE-4711" } }"""

    /** What a value is, by an exhaustive `when` over the sealed [Value]. */
    private fun describe(v: Value): String = when (v) {
        is Value.Number -> "number ${v.literal()}"
        is Value.Text -> "string ${v.value()}"
        is Value.Bytes -> "bytes ${v.hex()}"
        is Value.Array -> "array of ${v.size()}"
        is Value.Record -> "record of ${v.size()}"
        is Value.Variant -> "variant ${v.tag()}"
        is Value.Secret -> "a secret"
    }

    @Test
    fun readsAndLooksIntoValues() {
        val v = order.parseHaus()
        assertEquals("record of 3", describe(v))
        assertEquals(BigInteger.valueOf(7), v["id"]?.bigInteger)
        val (tag, args) = v["total"] as Value.Variant
        assertEquals("Money", tag)
        assertEquals("44.40", args[0].bigDecimal.toString())
        assertEquals("DE-4711", (v["status"] as Value.Variant).payload()["tracking"]?.string)
        assertNull(v["missing"])
        assertNull(v[0])
        val keys = (v as Value.Record).map { (key, _) -> key }
        assertEquals(listOf("id", "total", "status"), keys)
    }

    @Test
    fun writesValues() {
        val v = order.parseHaus()
        assertEquals("""{ id: 7, total: Money(44.40, EUR), status: Shipped { tracking: "DE-4711" } }""", v.toHaus())
        assertEquals("""{id:7,total:Money(44.40,EUR),status:Shipped{tracking:"DE-4711"}}""", v.toHaus(Layout.MINIMISED))
        assertEquals("1,\n2,\n", listOf(1.haus, 2.haus).toHaus())
        assertEquals("[1]\n", "[1]".formatHaus())
        assertEquals("{\n  a: 1,\n}\n", "{a:1}".formatHaus())
        assertEquals("Order{id:255}", "Order { id: 0xFF }".parseHaus().canonical())
        assertEquals(v.hash(), listOf(v).hashAll())
    }

    @Test
    fun buildsValues() {
        val built = hausRecord(
            "id" to 7.haus,
            "total" to hausVariant("Money", "44.40".toBigDecimal().haus, hausVariant("EUR")),
            "tags" to listOf("a".haus, "b".haus).toHausArray(),
            "paid" to true.haus,
        )
        assertEquals("""{ id: 7, total: Money(44.40, EUR), tags: ["a", "b"], paid: True }""", built.toHaus())
        assertEquals(built, built.toHaus().parseHaus())
        val e = assertFailsWith<HausException> { hausRecord("a" to 1.haus, "a" to 2.haus) }
        assertEquals(ErrorCode.DUPLICATE_KEY, e.code())
    }

    @Test
    fun readsStreamsAsSequences() {
        val values = "Log { a: 1 },\nHeartbeat,\n".byteInputStream().hausValues().toList()
        assertEquals(listOf("Log", "Heartbeat"), values.map { (it as Value.Variant).tag() })
        val e = assertFailsWith<HausException> { "1, 2".byteInputStream().hausValues(strict = true).toList() }
        assertEquals(ErrorCode.STREAM_TRUNCATED, e.code())
    }

    @Test
    fun convertsJson() {
        val v = """{"price": 19.90, "tags": ["a"], "note": null}""".importJson()
        assertEquals("""{ price: 19.90, tags: ["a"], note: None }""", v.toHaus())
        assertEquals(v, v.toHausJson().fromHausJson())
    }

    public data class DefaultHostRecord(
        val id: UUID,
        val price: Decimal,
        val date: LocalDate,
        val ym: YearMonth,
        val time: StdTime.Time,
        val dt: StdTime.DateTime,
        val at: StdTime.Instant,
        val zdt: StdTime.ZonedDateTime,
        val dur: StdTime.Duration,
        val tz: StdTime.TimeZone,
    )

    public data class LossyHostRecord(
        val price: BigDecimal,
        val at: java.time.Instant,
    )

    @Test
    fun defaultHostTypesInKotlin() {
        val schema = Schema.parse(
            """
            import std/uuid (Uuid)
            import std/time (Date, YearMonth, Time, DateTime, Instant, ZonedDateTime, Duration, TimeZone)
            type Doc = {
              id: Uuid,
              price: Decimal,
              date: Date,
              ym: YearMonth,
              time: Time,
              dt: DateTime,
              at: Instant,
              zdt: ZonedDateTime,
              dur: Duration,
              tz: TimeZone,
            }
            type Lossy = { price: Decimal, at: Instant }
            """.trimIndent(),
        )
        val uuid = "0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"
        val text = """{ id: Uuid("$uuid"), price: 19.90, date: Date("0000-02-29"), ym: YearMonth("0000-01"), """ +
            """time: Time("14:30:00.250"), dt: DateTime("2026-11-09T14:30:00.250"), """ +
            """at: Instant("2026-11-09T10:00:00.250+00:00"), """ +
            """zdt: ZonedDateTime("2027-03-29T10:00:00+01:00[Foo/Bar]"), """ +
            """dur: Duration("PT0.000S"), tz: TimeZone("Foo/Bar") }"""
        val codec = schema.codec<DefaultHostRecord>("Doc")
        val decoded = codec.decode(text)
        assertEquals(UUID.fromString(uuid), decoded.id)
        assertEquals(Decimal("19.90"), decoded.price)
        assertNotEquals(Decimal("19.9"), decoded.price)
        assertEquals(LocalDate.of(0, 2, 29), decoded.date)
        assertEquals(YearMonth.of(0, 1), decoded.ym)
        assertEquals(StdTime.Instant("2026-11-09T10:00:00.250+00:00"), decoded.at)
        assertEquals(text + "\n", codec.encode(decoded, FormatOptions.COMPACT))

        // Value.decimal and Decimal.haus extensions.
        assertEquals(Decimal("19.90"), "19.90".parseHaus().decimal)
        assertEquals("19.90".parseHaus(), Decimal("19.90").haus)

        // Opt-in lossy stdlib types still work in Kotlin data classes.
        val lossyCodec = schema.codec<LossyHostRecord>("Lossy")
        val lossy = lossyCodec.decode("""{ price: 19.90, at: Instant("2026-11-09T10:00:00.250+01:00") }""")
        assertEquals(BigDecimal("19.90"), lossy.price)
        assertEquals(java.time.Instant.parse("2026-11-09T09:00:00.250Z"), lossy.at)
    }
}
