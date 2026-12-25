// The order in Kotlin: the same steps as Order.java (and go/examples/order), on the same file,
// with the app's types as data classes and a sealed interface, and codecs for Money and LatLng.
// Run: ./gradlew :examples:orderKotlin (from jvm/).
package org.hausfmt.examples.order

import java.math.BigDecimal
import java.math.BigInteger
import java.time.LocalDate
import java.time.format.TextStyle
import java.util.Locale
import org.hausfmt.Codec
import org.hausfmt.FormatOptions
import org.hausfmt.HausException
import org.hausfmt.Schema
import org.hausfmt.Sources
import org.hausfmt.Value
import org.hausfmt.examples.SharedFiles
import org.hausfmt.ext.geo.GeoCodecs
import org.hausfmt.ext.money.MoneyCodecs
import org.hausfmt.kotlin.codec
import org.hausfmt.kotlin.component1
import org.hausfmt.kotlin.component2
import org.hausfmt.kotlin.decodeHaus
import org.hausfmt.kotlin.get
import org.hausfmt.kotlin.string

/** Integer cents, as payment APIs want them, and an ISO 4217 currency. */
public data class Amount(val cents: BigInteger, val currency: String)

/** A point in GeoJSON order. */
public data class LngLat(val lng: Double, val lat: Double) {
    override fun toString(): String = "[$lng, $lat]"
}

/** The schema's `closed < UserId String >`. */
public data class UserId(val id: String)

public sealed interface Status {
    public data object Pending : Status
    public data class Shipped(val tracking: String) : Status
    public data object Cancelled : Status
}

/** The app's type for the schema's `Root`, with the codecs' types. */
public data class AppOrder(
    val id: BigInteger,
    val customer: UserId,
    val placed: LocalDate,
    val total: Amount,
    val deliverTo: LngLat,
    val status: Status,
)

/**
 * Money(44.40, EUR) ↔ Amount(4440, "EUR"). The rule of Currency has checked the currency
 * before the codec runs; the codec adds a rule of its own: at most 2 decimal places.
 */
private val cents = Codec.of(
    MoneyCodecs.MONEY_ID, Amount::class.java,
    { v ->
        val (_, args) = v as Value.Variant
        val amount = args[0] as Value.Number
        val cents = amount.toBigDecimal().movePointRight(2)
        require(cents.stripTrailingZeros().scale() <= 0) { "${amount.literal()} has more than 2 decimal places" }
        Amount(cents.toBigIntegerExact(), (args[1] as Value.Variant).tag())
    },
    { a -> Value.variant("Money", Value.number(BigDecimal(a.cents, 2)), Value.variant(a.currency)) },
)

/** LatLng(38.7223, -9.1393) ↔ [-9.1393, 38.7223]; the rule of LatLng has checked the point. */
private val geoJson = Codec.of(
    GeoCodecs.LATLNG_ID, LngLat::class.java,
    { v -> (v as Value.Variant).args().map { (it as Value.Number).toDouble() }.let { (lat, lng) -> LngLat(lng, lat) } },
    { p -> Value.variant("LatLng", Value.float64(p.lat), Value.float64(p.lng)) },
)

public fun main() {
    // The schema imports @haus-fmt/money and @haus-fmt/geo: official packages, built into the
    // library with their rules, so nothing gives them. Reading is apart from compiling.
    val plain = Schema.compile(Sources.read(SharedFiles.path("order.schema.haus")))
    val root = plain.type("Root")
    val order = SharedFiles.read("order.haus").decodeToString()

    // Without codecs: Money is Money(Decimal, Currency), the Decimal as its exact text.
    val value = order.decodeHaus(root).value()
    val total = value["total"] as Value.Variant
    println("plain:  ${value["customer"]?.get(0)?.string} pays ${total[0]} ${(total[1] as Value.Variant).tag()}")

    // With codecs, set on the compiled schema: the fields have the codecs' types.
    val schema = plain.withCodec(cents, geoJson)
    val orders = schema.codec<AppOrder>("Root")
    val typed: AppOrder = orders.decode(order)
    println("typed:  ${typed.customer.id} pays ${typed.total.cents} cents, deliver to [lng, lat] ${typed.deliverTo}")
    println("placed: ${typed.placed}, a ${typed.placed.dayOfWeek.getDisplayName(TextStyle.FULL, Locale.ENGLISH)}")

    // The status is a sealed interface: `when` is exhaustive.
    when (val s = typed.status) {
        is Status.Shipped -> println("status: shipped, tracking ${s.tracking}")
        Status.Pending, Status.Cancelled -> println("status: not on its way")
    }

    // Encoding with the same codecs gives back the same haus text.
    print(orders.encode(typed, FormatOptions.COMPACT))

    // The packages' rules, in their schemas, are always checked: Eur is a valid tag, but not
    // ISO-shaped, with codecs or without. Codecs add rules of their own.
    val eur = order.replaceFirst("EUR", "Eur")
    try {
        eur.decodeHaus(root)
    } catch (e: HausException) {
        println("Eur without codecs: ${e.message}")
    }
    try {
        orders.decode(order.replaceFirst("44.40", "44.405"))
    } catch (e: HausException) {
        println("44.405 with codecs: ${e.message}")
    }
}

