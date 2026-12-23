//! `std/uuid` (spec §13.2): [`Uuid`], a tag around one lowercase RFC 9562
//! string, checked by its rule in `spec/std/uuid.schema.haus`.

use crate::de::{Decode, Decoder, Seen};
use crate::json::{FromJson, Json, ToJson};
use crate::ser::{Encode, Encoder};
use crate::{DecodeError, EncodeError, Ruled, Value};
use std::fmt;

#[doc(hidden)]
pub use crate::uuid_rules::__haus_rules;

/// A UUID: `Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")`.
///
/// haus type `std/uuid#Uuid`. Checked on construction; does not normalize
/// uppercase hex or alternate forms.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct Uuid(String);

impl Uuid {
    /// The type's id (spec §13.3).
    pub const ID: &'static str = "std/uuid#Uuid";

    /// The UUID, if `text` is an exact lowercase 8-4-4-4-12 hexadecimal UUID;
    /// otherwise why not. Does not normalize.
    pub fn new(text: impl Into<String>) -> Result<Self, String> {
        let text = text.into();
        let value = Value::string(text.as_str())
            .and_then(|s| Value::variant("Uuid", vec![s]))
            .map_err(|e| e.to_string())?;
        __haus_rules::Uuid::check(&value).map(|()| Uuid(text))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }

    pub fn into_string(self) -> String {
        self.0
    }
}

impl fmt::Display for Uuid {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl AsRef<str> for Uuid {
    fn as_ref(&self) -> &str {
        &self.0
    }
}

impl Decode for Uuid {
    fn decode_with(v: &Value, d: Decoder) -> Result<Self, DecodeError> {
        Self::decode_with_value(v, d).map(|(x, _)| x)
    }

    fn decode_with_value(v: &Value, d: Decoder) -> Result<Seen<Self>, DecodeError> {
        let shape = {
            let (tag, args) = crate::de::variant(v, "Uuid")?;
            if tag != "Uuid" {
                return Err(crate::de::unknown_tag(tag, &["Uuid"]));
            }
            let [a0] = crate::de::typed_args::<1>(tag, args, &["String"])?;
            let (s, v0) = crate::de::arg::<1, _>(tag, 0, a0, d, <String as Decode>::decode_with_value)?;
            let value = crate::de::tagged_value("Uuid", d, [v0])?;
            Ok((Uuid(s), value))
        };
        crate::de::ruled_value::<__haus_rules::Uuid, Self>(shape, d)
    }
}

impl Encode for Uuid {
    fn encode_with(&self, e: Encoder) -> Result<Value, EncodeError> {
        crate::ser::tagged("Uuid", e, |e| [e.string(&self.0)])
    }
}

impl FromJson for Uuid {
    fn from_json_with(j: &Json, d: Decoder) -> Result<Self, DecodeError> {
        Self::from_json_with_value(j, d).map(|(x, _)| x)
    }

    fn from_json_with_value(j: &Json, d: Decoder) -> Result<Seen<Self>, DecodeError> {
        let shape = {
            let (tag, r) = crate::json::de::variant(j, d, "Uuid")?;
            if tag != "Uuid" {
                return Err(crate::de::unknown_tag(tag, &["Uuid"]));
            }
            let [a0] = r.args::<1>()?;
            let d = r.inner()?;
            let (s, v0) = crate::json::de::arg::<1, _>(0, a0, d, <String as FromJson>::from_json_with_value)?;
            let value = crate::de::tagged_value("Uuid", d, [v0])?;
            Ok((Uuid(s), value))
        };
        crate::de::ruled_value::<__haus_rules::Uuid, Self>(shape, d)
    }
}

impl ToJson for Uuid {
    fn to_json_with(&self, e: Encoder) -> Result<Json, EncodeError> {
        crate::json::ser::tagged("Uuid", e, |e| [self.0.to_json_with(e)])
    }
}
