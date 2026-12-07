//! Stand-ins for the Foundation string and path helpers the Swift code leans on.

use std::cmp::Ordering;

/// `NSString.lastPathComponent`, for the `/`-separated paths git prints.
pub fn last_path_component(path: &str) -> &str {
    let t = path.trim_end_matches('/');
    if t.is_empty() {
        return if path.is_empty() { "" } else { "/" };
    }
    t.rsplit('/').next().unwrap_or(t)
}

/// `NSString.deletingLastPathComponent`.
pub fn deleting_last_path_component(path: &str) -> &str {
    let t = path.trim_end_matches('/');
    match t.rfind('/') {
        Some(0) => "/",
        Some(i) => &t[..i],
        None if t.is_empty() && !path.is_empty() => "/",
        None => "",
    }
}

/// `NSString.pathExtension` of a file name: `.gitignore` has none.
pub fn path_extension(name: &str) -> &str {
    let name = last_path_component(name);
    match name.rfind('.') {
        Some(i) if i > 0 => &name[i + 1..],
        _ => "",
    }
}

/// `NSString.deletingPathExtension` of a file name.
pub fn deleting_path_extension(name: &str) -> &str {
    let ext = path_extension(name);
    if ext.is_empty() {
        name
    } else {
        &name[..name.len() - ext.len() - 1]
    }
}

/// Close to `localizedStandardCompare` (Finder order): case-insensitive, runs of digits compared as numbers, punctuation before
/// digits before letters. Names that differ only in case put the lowercase one first.
pub fn localized_standard_compare(a: &str, b: &str) -> Ordering {
    fn class(c: char) -> u8 {
        if c.is_alphabetic() {
            2
        } else if c.is_numeric() {
            1
        } else {
            0
        }
    }
    fn number(it: &mut std::iter::Peekable<std::str::Chars<'_>>) -> String {
        let mut s = String::new();
        while let Some(c) = it.peek().copied().filter(char::is_ascii_digit) {
            s.push(c);
            it.next();
        }
        s.trim_start_matches('0').to_string()
    }
    let (mut x, mut y) = (a.chars().peekable(), b.chars().peekable());
    loop {
        let (c, d) = match (x.peek().copied(), y.peek().copied()) {
            (None, None) => break,
            (None, _) => return Ordering::Less,
            (_, None) => return Ordering::Greater,
            (Some(c), Some(d)) => (c, d),
        };
        let o = if c.is_ascii_digit() && d.is_ascii_digit() {
            let (m, n) = (number(&mut x), number(&mut y));
            m.len().cmp(&n.len()).then_with(|| m.cmp(&n))
        } else {
            x.next();
            y.next();
            class(c).cmp(&class(d)).then_with(|| c.to_lowercase().cmp(d.to_lowercase()))
        };
        if o != Ordering::Equal {
            return o;
        }
    }
    // Equal ignoring case and leading zeros: lowercase first.
    b.cmp(a)
}

/// Fills `⟦0⟧`, `⟦1⟧`… in a prompt kept in `assets/`, in one pass, so what is filled in is never read as a placeholder.
pub(crate) fn fill(template: &str, values: &[&str]) -> String {
    let mut out = String::with_capacity(template.len());
    let mut rest = template;
    while let Some((before, after)) = rest.split_once('⟦') {
        out.push_str(before);
        let (index, after) = after.split_once('⟧').expect("placeholder in a bundled template");
        out.push_str(values[index.parse::<usize>().expect("numbered placeholder")]);
        rest = after;
    }
    out + rest
}

/// `Int.formatted()` in English: thousands separated by commas.
pub(crate) fn grouped(n: i64) -> String {
    let digits = n.unsigned_abs().to_string();
    let mut out = String::new();
    for (i, c) in digits.chars().enumerate() {
        if i > 0 && (digits.len() - i).is_multiple_of(3) {
            out.push(',');
        }
        out.push(c);
    }
    if n < 0 {
        format!("-{out}")
    } else {
        out
    }
}

/// Percent-encoding with Foundation's `.urlPathAllowed` set.
pub(crate) fn encode_path(path: &str) -> String {
    let mut out = String::new();
    for b in path.bytes() {
        if b.is_ascii_alphanumeric() || b"!$&'()*+,-./:=@_~".contains(&b) {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

/// `s` unless `n` is 1.
pub(crate) fn plural(n: usize) -> &'static str {
    if n == 1 {
        ""
    } else {
        "s"
    }
}

/// Swift's `.dateTime.day().month(.abbreviated).year()` in English, in the machine's time zone: "Dec 7, 2026".
pub(crate) fn medium_date(date: chrono::DateTime<chrono::Utc>) -> String {
    date.with_timezone(&chrono::Local).format("%b %-d, %Y").to_string()
}

// Reading loose JSON the way Swift's `as?` casts do.

pub(crate) type Object = serde_json::Map<String, serde_json::Value>;

/// `as? String`, or "" when it isn't one.
pub(crate) fn json_str<'a>(o: &'a Object, key: &str) -> &'a str {
    o.get(key).and_then(serde_json::Value::as_str).unwrap_or("")
}

pub(crate) fn json_string(o: &Object, key: &str) -> Option<String> {
    o.get(key).and_then(serde_json::Value::as_str).map(String::from)
}

/// `as? Int`: a whole number, or a decimal cut down to one.
pub(crate) fn json_int(o: &Object, key: &str) -> Option<i64> {
    let v = o.get(key)?;
    v.as_i64().or_else(|| v.as_f64().map(|f| f as i64))
}

/// `as? [[String: Any]]`: empty unless every element is an object.
pub(crate) fn json_objects<'a>(o: &'a Object, key: &str) -> Vec<&'a Object> {
    let list = o.get(key).and_then(serde_json::Value::as_array);
    list.and_then(|a| a.iter().map(serde_json::Value::as_object).collect()).unwrap_or_default()
}

/// `as? [String]`: empty unless every element is a string.
pub(crate) fn json_strings(o: &Object, key: &str) -> Vec<String> {
    let list = o.get(key).and_then(serde_json::Value::as_array);
    list.and_then(|a| a.iter().map(|v| v.as_str().map(String::from)).collect()).unwrap_or_default()
}

pub(crate) fn iso_date(s: &str) -> Option<chrono::DateTime<chrono::Utc>> {
    chrono::DateTime::parse_from_rfc3339(s).ok().map(|d| d.to_utc())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn paths_read_like_foundation() {
        assert_eq!(last_path_component("a/b/c.rs"), "c.rs");
        assert_eq!(deleting_last_path_component("a/b/c.rs"), "a/b");
        assert_eq!(deleting_last_path_component("c.rs"), "");
        assert_eq!(path_extension("x/.gitignore"), "");
        assert_eq!(path_extension("a.test.ts"), "ts");
        assert_eq!(deleting_path_extension("openapi.json"), "openapi");
    }

    #[test]
    fn names_sort_like_the_finder() {
        let mut v = vec!["file10", "File2", "_x", "a", "B", "A", "1"];
        v.sort_by(|a, b| localized_standard_compare(a, b));
        assert_eq!(v, ["_x", "1", "a", "A", "B", "File2", "file10"]);
    }
}
