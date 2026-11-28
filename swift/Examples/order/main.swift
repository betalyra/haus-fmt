// The same order, decoded with the schema's own types and with the app's
// codecs. The same steps as go/examples/order and rust/examples/order, on
// the same files. Run: swift run order (from swift/).
import Foundation
import Haus

/// The root of the repository.
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

/// `UserId("usr_ada")`: a tag with one argument is a struct of one field.
struct UserId: Codable {
    let id: String
}

/// One of Pending, Shipped and Cancelled: an enum, a case per tag.
enum Status: Codable {
    case pending
    case shipped(tracking: String)
    case cancelled
}

/// @haus-fmt/money's `Money(Decimal, Currency)`: the amount exactly, and the
/// currency (`< >`, any tag) by its tag.
enum Money: Codable {
    case money(HausNumber, String)
}

/// @haus-fmt/geo's `LatLng(Float64, Float64)`: latitude first.
enum LatLng: Codable {
    case latLng(Double, Double)
}

/// The schema's Root with its own types.
struct PlainOrder: Codable {
    let id: Int
    let customer: UserId
    let placed: String
    let total: Money
    let deliverTo: LatLng
    let status: Status
}

/// The schema's Root with the codecs' types.
struct Order: Codable {
    let id: Int
    let customer: UserId
    let placed: Date
    let total: Amount
    let deliverTo: LngLat
    let status: Status
}

do {
    // The schema imports the official packages @haus-fmt/money and
    // @haus-fmt/geo, which are built in, with their rules: nothing gives them
    // to the compile. Reading the files is a step of its own; compiling reads
    // none.
    let sources = try HausSources.read(root.appendingPathComponent("examples/order.schema.haus").path)
    let plainSchema = try HausSchema.compile(sources)
    let schema = try plainSchema.with(codec: Cents()).with(codec: GeoJSON()).with(codec: DayAsDate())
    let order = try String(contentsOf: root.appendingPathComponent("examples/order.haus"), encoding: .utf8)

    // Without codecs: Money is Money(Decimal, Currency), the Decimal as its exact text.
    let plain = try plainSchema.decode(PlainOrder.self, from: order, as: "Root")
    if case .money(let amount, let currency) = plain.total {
        print("plain:  \(plain.customer.id) pays \(amount) \(currency)")
    }

    // With codecs: the fields have the codecs' types.
    let typed = try schema.decode(Order.self, from: order, as: "Root")
    print(
        "typed:  \(typed.customer.id) pays \(typed.total.cents) cents, deliver to [lng, lat] [\(typed.deliverTo.lng), \(typed.deliverTo.lat)]"
    )
    print("placed: \(DayAsDate.text(typed.placed)), a \(DayAsDate.weekday(typed.placed))")

    // Variants are enums: switch on them.
    switch typed.status {
    case .shipped(let tracking): print("status: shipped, tracking \(tracking)")
    case .pending, .cancelled: print("status: not on its way")
    }

    // Encoding with the same codecs gives back the same haus text.
    print(try schema.type("Root").stringify(typed, FormatOptions(layout: .compact)), terminator: "")

    // The packages' rules are on by default: Eur is a valid tag, but not
    // ISO-shaped, with codecs or without. Codecs add rules of their own.
    do {
        _ = try plainSchema.decode(
            PlainOrder.self, from: order.replacingOccurrences(of: "EUR", with: "Eur"), as: "Root")
    } catch {
        print("Eur without codecs: \(error)")
    }
    do {
        _ = try schema.decode(Order.self, from: order.replacingOccurrences(of: "44.40", with: "44.405"), as: "Root")
    } catch {
        print("44.405 with codecs: \(error)")
    }
} catch {
    print(error)
    exit(1)
}
