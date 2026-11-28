//! Codecs for the types of the rule `wgs84` (rules/wgs84.md, spec
//! §13.4): Rust types for the values the rule accepts. The rule itself is
//! [`crate::rules`], checked before any codec, these included.

use haus::Codec;

use crate::{BBox, LatLng};

/// A point the wgs84 rule accepts: −90 ≤ lat ≤ 90 and −180 ≤ lng ≤ 180,
/// in degrees. It keeps the floats as decoded: `-0` stays `-0`, and the
/// poles and the antimeridian are not normalised.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Point {
    lat: f64,
    lng: f64,
}

impl Point {
    /// The point at `lat`, `lng`; an error if either is out of range, NaN or infinite.
    pub fn new(lat: f64, lng: f64) -> Result<Point, String> {
        if !(-90.0..=90.0).contains(&lat) {
            Err(format!(
                "latitude {} out of range: the wgs84 rule takes -90 to 90",
                haus::for_message(&lat.to_string())
            ))
        } else if !(-180.0..=180.0).contains(&lng) {
            Err(format!(
                "longitude {} out of range: the wgs84 rule takes -180 to 180",
                haus::for_message(&lng.to_string())
            ))
        } else {
            Ok(Point { lat, lng })
        }
    }

    /// The latitude, in degrees north.
    pub fn lat(&self) -> f64 {
        self.lat
    }

    /// The longitude, in degrees east.
    pub fn lng(&self) -> f64 {
        self.lng
    }
}

impl TryFrom<LatLng> for Point {
    type Error = String;
    fn try_from(LatLng(lat, lng): LatLng) -> Result<Point, String> {
        Point::new(lat, lng)
    }
}

impl From<Point> for LatLng {
    fn from(p: Point) -> LatLng {
        LatLng(p.lat, p.lng)
    }
}

/// A box the wgs84 rule accepts, from its south-west corner to its
/// north-east one: both corners are [`Point`]s and `sw.lat` ≤ `ne.lat`. The
/// longitudes aren't ordered: `sw.lng` > `ne.lng` crosses the antimeridian.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Bounds {
    sw: Point,
    ne: Point,
}

impl Bounds {
    /// The box from `sw` to `ne`; an error if `sw` is north of `ne`.
    pub fn new(sw: Point, ne: Point) -> Result<Bounds, String> {
        if sw.lat <= ne.lat {
            Ok(Bounds { sw, ne })
        } else {
            Err(format!("the south-west corner (latitude {}) is north of the north-east one ({})", sw.lat, ne.lat))
        }
    }

    /// The south-west corner.
    pub fn sw(&self) -> Point {
        self.sw
    }

    /// The north-east corner.
    pub fn ne(&self) -> Point {
        self.ne
    }

    /// Whether the box crosses the antimeridian: its west edge is east of its east edge.
    pub fn crosses_antimeridian(&self) -> bool {
        self.sw.lng > self.ne.lng
    }
}

impl TryFrom<BBox> for Bounds {
    type Error = String;
    fn try_from(BBox(sw, ne): BBox) -> Result<Bounds, String> {
        let corner = |p: LatLng| Point::try_from(p).map_err(|e| format!("a corner: {e}"));
        Bounds::new(corner(sw)?, corner(ne)?)
    }
}

impl From<Bounds> for BBox {
    fn from(b: Bounds) -> BBox {
        BBox(b.sw.into(), b.ne.into())
    }
}

/// The wgs84 rule's codec for `@haus-fmt/geo@1#LatLng`: `LatLng(38.7223, -9.1393)` ↔ [`Point`].
pub struct Wgs84;

impl Codec for Wgs84 {
    const ID: &'static str = LatLng::ID;
    type Base = LatLng;
    type Target = Point;
    type Error = String;

    fn decode(point: LatLng) -> Result<Point, String> {
        point.try_into()
    }

    fn encode(point: &Point) -> LatLng {
        (*point).into()
    }
}

/// The wgs84 rule's codec for `@haus-fmt/geo@1#BBox`: `BBox(LatLng(…), LatLng(…))` ↔ [`Bounds`].
/// It checks the corners too, so it needs no [`Wgs84`] for them (the rule
/// checks them anyway before it runs).
pub struct Wgs84BBox;

impl Codec for Wgs84BBox {
    const ID: &'static str = BBox::ID;
    type Base = BBox;
    type Target = Bounds;
    type Error = String;

    fn decode(bbox: BBox) -> Result<Bounds, String> {
        bbox.try_into()
    }

    fn encode(bounds: &Bounds) -> BBox {
        (*bounds).into()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn point(text: &str) -> Result<Point, String> {
        Wgs84::decode(haus::from_str(text).map_err(|e| e.to_string())?)
    }

    fn bounds(text: &str) -> Result<Bounds, String> {
        Wgs84BBox::decode(haus::from_str(text).map_err(|e| e.to_string())?)
    }

    fn encode(p: &Point) -> String {
        haus::to_string(&Wgs84::encode(p)).unwrap()
    }

    /// The rule's rejection, as `rule-rejected` with the type's id and the rule's name.
    fn rule_rejected<T: std::fmt::Debug>(decoded: Result<T, haus::Error>, id: &str, rule: &str) {
        let Err(haus::Error::Decode(e)) = decoded else { panic!("{decoded:?}") };
        assert_eq!(e.code, haus::ErrorCode::RuleRejected, "{e}");
        let rejection = e.rejection().unwrap();
        assert_eq!((rejection.type_id(), rejection.rule()), (id, Some(rule)));
    }

    /// `LatLng` and `BBox` are structs, which check their rules themselves:
    /// decoded through the codecs, a value a rule rejects is `rule-rejected`,
    /// not the codec's.
    #[test]
    fn a_value_the_rule_rejects_is_rule_rejected_through_the_codecs() {
        rule_rejected(haus::from_str::<haus::Coded<Wgs84>>("LatLng(91, 0)"), LatLng::ID, "wgs84");
        rule_rejected(haus::from_str::<LatLng>("LatLng(91, 0)"), LatLng::ID, "wgs84");
        let inside = "BBox(LatLng(0, 0), LatLng(91, 0))";
        rule_rejected(haus::from_str::<haus::Coded<Wgs84BBox>>(inside), LatLng::ID, "wgs84");
        let south_of = "BBox(LatLng(10, 0), LatLng(0, 10))";
        rule_rejected(haus::from_str::<haus::Coded<Wgs84BBox>>(south_of), BBox::ID, "wgs84");
    }

    #[test]
    fn the_range_is_checked_on_the_decoded_float() {
        // Rounds to 90 (and to 180): accepted, and written back as the float it is.
        let p = point("LatLng(90.00000000000000001, 180.00000000000000001)").unwrap();
        assert_eq!((p.lat(), p.lng()), (90.0, 180.0));
        assert_eq!(encode(&p), "LatLng(90, 180)");
        let p = point("LatLng(-90.00000000000000001, -180.00000000000000001)").unwrap();
        assert_eq!(encode(&p), "LatLng(-90, -180)");
        // The next float above 90 is not.
        assert!(point("LatLng(90.00000000000002, 0)").is_err());
        assert!(point(&format!("LatLng({}, 0)", f64::from_bits(90f64.to_bits() + 1))).is_err());
        assert!(point(&format!("LatLng(0, {})", f64::from_bits(180f64.to_bits() + 1))).is_err());
    }

    #[test]
    fn negative_zero_is_kept() {
        let p = point("LatLng(-0, -0)").unwrap();
        assert!(p.lat().is_sign_negative() && p.lng().is_sign_negative());
        assert_eq!(encode(&p), "LatLng(-0, -0)");
        let p = point("LatLng(0, 0)").unwrap();
        assert!(p.lat().is_sign_positive());
        assert_eq!(encode(&p), "LatLng(0, 0)");
    }

    #[test]
    fn nan_and_the_infinities_are_rejected() {
        for bad in ["NaN", "Infinity", "NegInfinity"] {
            assert!(point(&format!("LatLng({bad}, 0)")).unwrap_err().contains("latitude"), "{bad}");
            assert!(point(&format!("LatLng(0, {bad})")).unwrap_err().contains("longitude"), "{bad}");
        }
        assert!(Point::new(f64::NAN, 0.0).is_err());
        assert!(Point::new(0.0, f64::INFINITY).is_err());
        assert!(Point::new(f64::NEG_INFINITY, 0.0).is_err());
    }

    #[test]
    fn poles_and_the_antimeridian_are_not_normalised() {
        assert_ne!(point("LatLng(90, 10)").unwrap(), point("LatLng(90, 20)").unwrap());
        assert_eq!(encode(&point("LatLng(0, -180)").unwrap()), "LatLng(0, -180)");
        assert_eq!(encode(&point("LatLng(0, 180)").unwrap()), "LatLng(0, 180)");
    }

    #[test]
    fn a_box_may_cross_the_antimeridian() {
        let b = bounds("BBox(LatLng(0, 170), LatLng(10, -170))").unwrap();
        assert!(b.crosses_antimeridian());
        assert_eq!(haus::to_string(&Wgs84BBox::encode(&b)).unwrap(), "BBox(LatLng(0, 170), LatLng(10, -170))");
        assert!(!bounds("BBox(LatLng(0, -170), LatLng(10, 170))").unwrap().crosses_antimeridian());
        // The longitudes are never compared for acceptance, -180 and 180 included.
        assert!(bounds("BBox(LatLng(0, 180), LatLng(10, -180))").is_ok());
    }

    #[test]
    fn the_latitudes_are_ordered() {
        assert!(bounds("BBox(LatLng(5, 5), LatLng(5, 5))").is_ok());
        assert!(bounds("BBox(LatLng(-0, 0), LatLng(0, 0))").is_ok());
        assert!(bounds("BBox(LatLng(0, 0), LatLng(-0, 0))").is_ok(), "-0 = 0: not south of it");
        let e = bounds("BBox(LatLng(10, 0), LatLng(0, 1))").unwrap_err();
        assert!(e.contains("north of the north-east"), "{e}");
        // A corner out of range: the rule of LatLng rejects it, at the corner.
        let e = bounds("BBox(LatLng(0, 0), LatLng(91, 1))").unwrap_err();
        assert!(e.starts_with("(BBox)[1]: latitude 91 out of range"), "{e}");
        assert!(bounds("BBox(LatLng(NaN, 0), LatLng(1, 1))").is_err());
    }
}
