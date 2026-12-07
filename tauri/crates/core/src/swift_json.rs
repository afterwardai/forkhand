//! No Swift counterpart: reading and writing files the way the Swift app does, so both apps can share them.
//!
//! Dates: `JSONEncoder.DateEncodingStrategy.iso8601` is whole seconds with a `Z` (Swift's decoder rejects fractions). A plain
//! `JSONEncoder` writes seconds since 2001-01-01. Both forms are accepted when reading.

use std::io;
use std::path::{Path, PathBuf};

use chrono::{DateTime, TimeZone, Utc};
use serde::de::{DeserializeOwned, Error as _};
use serde::{Deserialize, Deserializer, Serializer};

/// Unix time of 2001-01-01T00:00:00Z, Foundation's reference date.
const REFERENCE: i64 = 978_307_200;

pub fn from_reference(seconds: f64) -> Option<DateTime<Utc>> {
    let micros = ((seconds + REFERENCE as f64) * 1_000_000.0).round() as i64;
    Utc.timestamp_micros(micros).single()
}

pub fn to_reference(date: &DateTime<Utc>) -> f64 {
    (date.timestamp() - REFERENCE) as f64 + f64::from(date.timestamp_subsec_micros()) / 1_000_000.0
}

pub fn iso_string(date: &DateTime<Utc>) -> String {
    date.format("%Y-%m-%dT%H:%M:%SZ").to_string()
}

#[derive(Deserialize)]
#[serde(untagged)]
enum AnyDate {
    Text(String),
    Seconds(f64),
}

impl AnyDate {
    fn date<E: serde::de::Error>(self) -> Result<DateTime<Utc>, E> {
        match self {
            AnyDate::Text(s) => DateTime::parse_from_rfc3339(&s).map(|d| d.with_timezone(&Utc)).map_err(E::custom),
            AnyDate::Seconds(n) => from_reference(n).ok_or_else(|| E::custom("date out of range")),
        }
    }
}

pub mod iso8601 {
    use super::*;
    pub fn serialize<S: Serializer>(date: &DateTime<Utc>, s: S) -> Result<S::Ok, S::Error> {
        s.serialize_str(&iso_string(date))
    }
    pub fn deserialize<'de, D: Deserializer<'de>>(d: D) -> Result<DateTime<Utc>, D::Error> {
        AnyDate::deserialize(d)?.date()
    }
}

pub mod iso8601_opt {
    use super::*;
    pub fn serialize<S: Serializer>(date: &Option<DateTime<Utc>>, s: S) -> Result<S::Ok, S::Error> {
        match date {
            Some(d) => s.serialize_str(&iso_string(d)),
            None => s.serialize_none(),
        }
    }
    pub fn deserialize<'de, D: Deserializer<'de>>(d: D) -> Result<Option<DateTime<Utc>>, D::Error> {
        Option::<AnyDate>::deserialize(d)?.map(AnyDate::date).transpose()
    }
}

/// A plain `JSONEncoder`'s dates: seconds since 2001.
pub mod reference {
    use super::*;
    pub fn serialize<S: Serializer>(date: &DateTime<Utc>, s: S) -> Result<S::Ok, S::Error> {
        s.serialize_f64(to_reference(date))
    }
    pub fn deserialize<'de, D: Deserializer<'de>>(d: D) -> Result<DateTime<Utc>, D::Error> {
        AnyDate::deserialize(d)?.date()
    }
}

pub mod reference_opt {
    use super::*;
    pub fn serialize<S: Serializer>(date: &Option<DateTime<Utc>>, s: S) -> Result<S::Ok, S::Error> {
        match date {
            Some(d) => s.serialize_f64(to_reference(d)),
            None => s.serialize_none(),
        }
    }
    pub fn deserialize<'de, D: Deserializer<'de>>(d: D) -> Result<Option<DateTime<Utc>>, D::Error> {
        Option::<AnyDate>::deserialize(d)?.map(AnyDate::date).transpose()
    }
}

/// Swift's `(try? c.decode(..)) ?? default`: a value of the wrong shape becomes the default instead of failing the whole file.
pub fn lenient<'de, D, T>(d: D) -> Result<T, D::Error>
where
    D: Deserializer<'de>,
    T: DeserializeOwned + Default,
{
    let value = serde_json::Value::deserialize(d).map_err(D::Error::custom)?;
    Ok(serde_json::from_value(value).unwrap_or_default())
}

/// `UUID().uuidString`.
pub fn new_id() -> String {
    uuid::Uuid::new_v4().to_string().to_uppercase()
}

/// `<Application Support>/forkhand`: `~/.local/share/forkhand` on Linux, `%APPDATA%\forkhand` on Windows.
pub fn app_support() -> PathBuf {
    dirs::data_dir().unwrap_or_else(std::env::temp_dir).join("forkhand")
}

/// `<Caches>/forkhand`.
pub fn caches() -> PathBuf {
    dirs::cache_dir().unwrap_or_else(std::env::temp_dir).join("forkhand")
}

/// Writes through a temporary file in the same folder, so a reader never sees half a file. Parent folders are made.
pub fn write_atomic(path: &Path, bytes: &[u8]) -> io::Result<()> {
    let parent = path.parent().filter(|p| !p.as_os_str().is_empty()).unwrap_or_else(|| Path::new("."));
    std::fs::create_dir_all(parent)?;
    let name = path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    let temp = parent.join(format!(".{name}.{}.tmp", new_id()));
    std::fs::write(&temp, bytes)?;
    std::fs::rename(&temp, path).inspect_err(|_| {
        let _ = std::fs::remove_file(&temp);
    })
}
