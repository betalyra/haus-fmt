//! R8: distinct default host types (`Decimal`, `std/time`, `std/uuid`):
//! strict constructors accepting exact haus spellings only (no normalizing),
//! private inner fields, lossless round-tripping.

use haus::{Decimal, ErrorCode, time, uuid::Uuid};

#[test]
fn decimal_new_accepts_exact_haus_spellings_only() {
    for good in ["0", "-0", "42", "-42", "19.90", "0.00", "1e5", "1e0", "15e2", "-1.5e-10"] {
        let d = Decimal::new(good).unwrap_or_else(|e| panic!("rejected {good}: {e}"));
        assert_eq!(d.as_str(), good);
        assert_eq!(d.to_string(), good);
        assert_eq!(Decimal::parse(good), Some(d));
    }
    assert_ne!(Decimal::new("19.90").unwrap(), Decimal::new("19.9").unwrap());
    assert_ne!(Decimal::new("15e2").unwrap(), Decimal::new("1.5e3").unwrap());
    assert_ne!(Decimal::new("-0").unwrap(), Decimal::new("0").unwrap());

    for bad in [
        "1E+05", "1E5", "1e+5", "1e05", "1e-0", "1_000", "0xFF", "0b10", "01", "-01", "+1", "1.", ".5", "", " 1",
        "NaN", "Infinity",
    ] {
        let err = Decimal::new(bad).expect_err(&format!("accepted {bad:?}"));
        assert_eq!(err.code, ErrorCode::InvalidNumber, "{bad:?}: {err}");
        assert_eq!(Decimal::parse(bad), None, "{bad:?}");
    }

    assert_eq!(Decimal::new(&"9".repeat(1001)).unwrap_err().code, ErrorCode::NumberTooLong);
    assert_eq!(Decimal::new("1e9999").unwrap_err().code, ErrorCode::ExponentTooLarge);
}

#[test]
fn uuid_new_is_strict_and_round_trips() {
    let valid = "0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57";
    let u = Uuid::new(valid).unwrap();
    assert_eq!(u.as_str(), valid);
    assert_eq!(u.to_string(), valid);
    assert_eq!(u.as_ref(), valid);
    assert_eq!(u.clone().into_string(), valid);
    assert_eq!(haus::to_string(&u).unwrap(), format!(r#"Uuid("{valid}")"#));
    assert_eq!(haus::from_str::<Uuid>(&format!(r#"Uuid("{valid}")"#)).unwrap(), u);
    let json = haus::json::to_string(&u).unwrap();
    assert_eq!(haus::json::from_str::<Uuid>(&json).unwrap(), u);

    // Uppercase, braced, unhyphenated, empty: rejected, never normalized.
    for bad in [
        "0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57",
        "{0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57}",
        "0190c7a85b6e7d3f9a416c2e8f1b0d57",
        "",
    ] {
        assert!(Uuid::new(bad).is_err(), "accepted {bad:?}");
    }
}

#[test]
fn time_new_accepts_exact_haus_spellings_only() {
    assert_eq!(time::Date::new("2026-11-09").unwrap().as_str(), "2026-11-09");
    assert!(time::Date::new("20261109").is_err());
    assert_eq!(time::Instant::new("2026-11-09T14:30:00Z").unwrap().as_str(), "2026-11-09T14:30:00Z");
    assert_eq!(time::Instant::new("2026-11-09T14:30:00+00:00").unwrap().as_str(), "2026-11-09T14:30:00+00:00");
    assert_ne!(
        time::Instant::new("2026-11-09T14:30:00Z").unwrap(),
        time::Instant::new("2026-11-09T14:30:00+00:00").unwrap()
    );
    assert!(time::Instant::new("2026-11-09T14:30:00z").is_err());
    assert!(time::DateTime::new("2026-11-09t14:30:00").is_err());
}
