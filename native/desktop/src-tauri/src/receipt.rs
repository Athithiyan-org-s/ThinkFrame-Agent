// Reject duplicate field names before any object can overwrite a prior value.
use serde::de::{Deserialize, Deserializer, Error, MapAccess, SeqAccess, Visitor};
use serde_json::{Map, Value};
use std::fmt;

struct Receipt(Value);

impl<'de> Deserialize<'de> for Receipt {
    fn deserialize<D: Deserializer<'de>>(decoder: D) -> Result<Self, D::Error> {
        decoder.deserialize_any(Fields)
    }
}

struct Fields;

impl<'de> Visitor<'de> for Fields {
    type Value = Receipt;

    fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
        f.write_str("a JSON receipt with distinct fields")
    }

    fn visit_map<A: MapAccess<'de>>(self, mut entries: A) -> Result<Receipt, A::Error> {
        let mut object = Map::new();
        while let Some(key) = entries.next_key::<String>()? {
            if object.contains_key(&key) {
                return Err(A::Error::custom("ambiguous receipt"));
            }
            object.insert(key, entries.next_value::<Receipt>()?.0);
        }
        Ok(Receipt(Value::Object(object)))
    }

    fn visit_seq<A: SeqAccess<'de>>(self, mut entries: A) -> Result<Receipt, A::Error> {
        let mut array = Vec::new();
        while let Some(value) = entries.next_element::<Receipt>()? {
            array.push(value.0);
        }
        Ok(Receipt(Value::Array(array)))
    }

    fn visit_str<E: Error>(self, value: &str) -> Result<Receipt, E> {
        Ok(Receipt(value.into()))
    }
    fn visit_i64<E: Error>(self, value: i64) -> Result<Receipt, E> {
        Ok(Receipt(value.into()))
    }
    fn visit_u64<E: Error>(self, value: u64) -> Result<Receipt, E> {
        Ok(Receipt(value.into()))
    }
    fn visit_f64<E: Error>(self, value: f64) -> Result<Receipt, E> {
        if !value.is_finite() {
            return Err(E::custom("invalid number"));
        }
        Ok(Receipt(value.into()))
    }
    fn visit_bool<E: Error>(self, value: bool) -> Result<Receipt, E> {
        Ok(Receipt(value.into()))
    }
    fn visit_unit<E: Error>(self) -> Result<Receipt, E> {
        Ok(Receipt(Value::Null))
    }
}

pub(crate) fn decode(data: &[u8]) -> serde_json::Result<Value> {
    serde_json::from_slice::<Receipt>(data).map(|row| row.0)
}
