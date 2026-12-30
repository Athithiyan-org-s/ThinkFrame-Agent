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

pub(crate) fn valid_state(row: &Value) -> bool {
    matches!(
        row["state"].as_str(),
        Some("queued" | "running" | "succeeded" | "failed" | "cancelled" | "reconciliation_required")
    )
}

// Check nested objective steps as well as direct replies before crossing IPC.
// Recovery index entries only describe release state and carry no answer.
pub(crate) fn hosted(value: &Value, workspace: &str, actor: &str) -> bool {
    match value {
        Value::Array(items) => items.iter().all(|item| hosted(item, workspace, actor)),
        Value::Object(fields) => {
            if (value["kind"] == "gemini_chat" || fields.contains_key("answer"))
                && !released_or_withheld(value, workspace, actor)
            {
                return false;
            }
            fields.values().all(|item| hosted(item, workspace, actor))
        }
        _ => true,
    }
}

fn released_or_withheld(row: &Value, workspace: &str, actor: &str) -> bool {
    if row["kind"] != "gemini_chat"
        || row["workspace_id"] != workspace
        || row["actor_id"] != actor
        || !valid_state(row)
        || !row["id"].as_str().is_some_and(|id| !id.is_empty())
    {
        return false;
    }
    let succeeded = row["state"] == "succeeded";
    if row["answer_state"] != "available" {
        return row["answer"].is_null()
            && row["usage"].is_null()
            && row["receipt"].is_null()
            && row["timing"].is_null()
            && matches!(
                (succeeded, row["answer_state"].as_str()),
                (true, Some("accounting_pending")) | (false, Some("not_available"))
            );
    }
    let usage = &row["usage"];
    let (Some(input), Some(output), Some(total), Some(limit)) = (
        usage["input_tokens"].as_u64(),
        usage["output_tokens"].as_u64(),
        usage["total_tokens"].as_u64(),
        row["max_output"].as_u64(),
    ) else {
        return false;
    };
    let receipt = &row["receipt"];
    let timing = &row["timing"];
    succeeded
        && row["answer"].as_str().is_some_and(|s| !s.trim().is_empty() && s.len() <= 12000)
        && usage["cost_status"] == "zero_verified"
        && (1..=512).contains(&limit)
        && (1..=limit).contains(&output)
        && input <= 1_000_000
        && (input + output..=1_000_000).contains(&total)
        && (receipt.is_null() || (receipt["request_id"] == row["id"]
            && receipt["release_delay_ms"].as_u64().is_some_and(|n| n <= 9_007_199_254_740_991)))
        && (timing.is_null() || (matches!(timing["finish_reason"].as_str(), Some("stop" | "length"))
            && matches!((timing["first_delta_ms"].as_u64(), timing["stream_ms"].as_u64()),
                (Some(first), Some(duration)) if first <= duration && duration <= 120_000)))
}
