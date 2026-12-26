// Count line insertions and deletions using a rolling longest-common-subsequence
// row. Never interpret source, resolve paths or return user text.
use serde_json::{json, Value};

pub fn measure(input: &str) -> Result<Value, &'static str> {
    let normalized = input.replace("\r\n", "\n");
    let mut pieces = normalized.split("\n--- revised ---\n");
    let left = pieces.next().ok_or("INVALID_INPUT")?;
    let right = pieces.next().ok_or("INVALID_INPUT")?;
    if pieces.next().is_some() { return Err("INVALID_INPUT"); }
    let before: Vec<_> = left.lines().take(513).collect();
    let after: Vec<_> = right.lines().take(513).collect();
    if before.len() > 512 || after.len() > 512 { return Err("INVALID_INPUT"); }
    let mut length = vec![0usize; after.len()+1];
    for a in &before {
        let mut diagonal = 0;
        for (column, b) in after.iter().enumerate() {
            let prior = length[column+1];
            length[column+1] = if a == b { diagonal+1 } else { prior.max(length[column]) };
            diagonal = prior;
        }
    }
    let retained = length[after.len()];
    Ok(json!({"unchanged":retained, "removed":before.len()-retained, "added":after.len()-retained}))
}
