//! NeonWave acoustic fingerprint engine.
//!
//! Kotlin decodes audio to mono 16-bit PCM and feeds it here through JNI.
//! Fingerprints are produced by the pure-Rust `chromaprint-next` port, so the
//! result is compatible with Chromaprint/AcoustID and stable across formats.
//!
//! Matching is deliberately conservative: it aligns fingerprints by a small
//! time offset and compares 32-bit sub-fingerprints. The result is a similarity
//! score (0..1), never an automatic deletion decision.

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};

use chromaprint::{decode_fingerprint, fingerprint_audio, Algorithm, Fingerprinter};
use jni::objects::{JObject, JShortArray, JString};
use jni::sys::{jboolean, jfloat, jint, jintArray, jlong, jstring, JNI_FALSE, JNI_TRUE};
use jni::JNIEnv;

/// Default alignment window in fingerprint items. One item is roughly 0.12 s,
/// so 16 items covers about two seconds of encoder/intro delay.
pub const DEFAULT_MAX_SHIFT: i32 = 16;

/// Default similarity threshold. 1.0 means identical fingerprints, 0.0 means
/// completely different. Same recording encoded differently normally lands
/// well above 0.8; unrelated tracks stay below 0.6.
pub const DEFAULT_THRESHOLD: f32 = 0.78;

/// Compute a raw Chromaprint fingerprint from mono/stereo interleaved PCM.
pub fn fingerprint_samples(
    samples: &[i16],
    sample_rate: u32,
    channels: u16,
) -> Result<Vec<u32>, String> {
    if samples.is_empty() {
        return Err("empty audio".to_string());
    }
    let fingerprint = fingerprint_audio(samples, sample_rate, channels, Algorithm::default())
        .map_err(|error| error.to_string())?;
    if fingerprint.raw.is_empty() {
        return Err("fingerprint is empty".to_string());
    }
    Ok(fingerprint.raw)
}

fn duration_compatible(a: i64, b: i64) -> bool {
    if a <= 0 || b <= 0 {
        return true;
    }
    let diff = (a - b).abs();
    let max = a.max(b);
    // Report durations can differ by a couple of seconds because of encoder
    // delay or metadata rounding. 10% (at least 5 s) is a safe prefilter.
    diff <= 5_000.max(max / 10)
}

/// Compare two raw fingerprints with time-offset alignment.
///
/// `hash_a`/`hash_b` are precomputed SimHashes. They are cheap prefilter data:
/// if two long fingerprints have very different SimHashes they cannot be the
/// same recording, so the more expensive bit comparison is skipped.
pub fn similarity_with_hashes(
    a: &[u32],
    b: &[u32],
    hash_a: u32,
    hash_b: u32,
    max_shift: i32,
) -> f32 {
    if a.is_empty() || b.is_empty() {
        return 0.0;
    }
    let min_len = a.len().min(b.len());
    if min_len < 8 {
        return 0.0;
    }
    if min_len >= 64 && (hash_a ^ hash_b).count_ones() > 12 {
        return 0.0;
    }

    let max_shift = max_shift.clamp(0, 64) as i64;
    let min_overlap = (min_len / 2).max(8);
    let mut best_ber = 1.0_f32;

    for shift in -max_shift..=max_shift {
        let (a_start, b_start) = if shift >= 0 {
            (0_usize, shift as usize)
        } else {
            ((-shift) as usize, 0_usize)
        };
        let overlap = a
            .len()
            .saturating_sub(a_start)
            .min(b.len().saturating_sub(b_start));
        if overlap < min_overlap {
            continue;
        }

        let mut errors: u64 = 0;
        for index in 0..overlap {
            errors += (a[a_start + index] ^ b[b_start + index]).count_ones() as u64;
        }
        let ber = errors as f32 / (overlap as f32 * 32.0);
        if ber < best_ber {
            best_ber = ber;
        }
    }

    if best_ber > 1.0 {
        0.0
    } else {
        (1.0 - best_ber).clamp(0.0, 1.0)
    }
}

/// Convenience wrapper used by tests and the JNI similarity call.
pub fn similarity(a: &[u32], b: &[u32], max_shift: i32) -> f32 {
    similarity_with_hashes(
        a,
        b,
        chromaprint::hash_fingerprint(a),
        chromaprint::hash_fingerprint(b),
        max_shift,
    )
}

/// Conservative greedy clustering.
///
/// Every track is compared with the representative of each existing group.
/// A track joins the most similar group only when the score reaches
/// `threshold`. This avoids union-find chains (A~B, B~C but A!~C) that can
/// merge unrelated recordings. Groups with a single member are returned too;
/// the UI filters them out.
pub fn group_fingerprints(
    fingerprints: &[Vec<u32>],
    durations_ms: &[i64],
    threshold: f32,
    max_shift: i32,
) -> Vec<i32> {
    let threshold = threshold.clamp(0.5, 0.99);
    let hashes: Vec<u32> = fingerprints
        .iter()
        .map(|fingerprint| {
            if fingerprint.is_empty() {
                0
            } else {
                chromaprint::hash_fingerprint(fingerprint)
            }
        })
        .collect();

    let mut labels = vec![-1_i32; fingerprints.len()];
    let mut representatives: Vec<usize> = Vec::new();

    for index in 0..fingerprints.len() {
        if fingerprints[index].is_empty() {
            continue;
        }

        let mut best_group: Option<(usize, f32)> = None;
        for (group, &representative) in representatives.iter().enumerate() {
            let left_duration = durations_ms.get(index).copied().unwrap_or(0);
            let right_duration = durations_ms.get(representative).copied().unwrap_or(0);
            if !duration_compatible(left_duration, right_duration) {
                continue;
            }
            let score = similarity_with_hashes(
                &fingerprints[index],
                &fingerprints[representative],
                hashes[index],
                hashes[representative],
                max_shift,
            );
            if score >= threshold && best_group.map_or(true, |(_, best)| score > best) {
                best_group = Some((group, score));
            }
        }

        if let Some((group, _)) = best_group {
            labels[index] = group as i32;
        } else {
            let group = representatives.len();
            representatives.push(index);
            labels[index] = group as i32;
        }
    }

    labels
}

// ---------------------------------------------------------------------------
// JNI bridge
// ---------------------------------------------------------------------------

struct Session {
    fingerprinter: Fingerprinter,
    started: bool,
    finished: bool,
}

impl Session {
    fn new() -> Self {
        Self {
            fingerprinter: Fingerprinter::new(Algorithm::default()),
            started: false,
            finished: false,
        }
    }
}

static SESSIONS: OnceLock<Mutex<HashMap<u64, Session>>> = OnceLock::new();
static NEXT_SESSION_ID: AtomicU64 = AtomicU64::new(1);

fn sessions() -> &'static Mutex<HashMap<u64, Session>> {
    SESSIONS.get_or_init(|| Mutex::new(HashMap::new()))
}

fn lock_sessions() -> std::sync::MutexGuard<'static, HashMap<u64, Session>> {
    sessions()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn read_string(env: &mut JNIEnv, value: &JString) -> Result<String, String> {
    env.get_string(value)
        .map(|text| text.to_string_lossy().into_owned())
        .map_err(|error| error.to_string())
}

macro_rules! jni_guard {
    ($env:expr, $fallback:expr, $body:block) => {
        match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| $body)) {
            Ok(value) => value,
            Err(_) => {
                let _ = $env.throw_new("java/lang/RuntimeException", "native fingerprint panic");
                $fallback
            }
        }
    };
}

// JNI mangles '_' in the package name as "_1". For com.example.audio_player
// the exported names must start with Java_com_example_audio_1player_.
#[no_mangle]
pub extern "system" fn Java_com_example_audio_1player_AcousticFingerprintBridge_nativeCreate(
    mut env: JNIEnv,
    _this: JObject,
) -> jlong {
    jni_guard!(&mut env, 0, {
        let id = NEXT_SESSION_ID.fetch_add(1, Ordering::Relaxed);
        lock_sessions().insert(id, Session::new());
        id as jlong
    })
}

#[no_mangle]
pub extern "system" fn Java_com_example_audio_1player_AcousticFingerprintBridge_nativeStart(
    mut env: JNIEnv,
    _this: JObject,
    handle: jlong,
    sample_rate: jint,
    channels: jint,
) -> jboolean {
    jni_guard!(&mut env, JNI_FALSE, {
        if sample_rate < 1_000 || sample_rate > 384_000 {
            let _ = env.throw_new(
                "java/lang/IllegalArgumentException",
                "unsupported sample rate",
            );
            return JNI_FALSE;
        }
        if channels < 1 || channels > 2 {
            let _ = env.throw_new(
                "java/lang/IllegalArgumentException",
                "only mono and stereo are supported",
            );
            return JNI_FALSE;
        }
        let mut guard = lock_sessions();
        let Some(session) = guard.get_mut(&(handle as u64)) else {
            let _ = env.throw_new("java/lang/IllegalStateException", "unknown session");
            return JNI_FALSE;
        };
        if session.started {
            let _ = env.throw_new("java/lang/IllegalStateException", "already started");
            return JNI_FALSE;
        }
        match session
            .fingerprinter
            .start(sample_rate as u32, channels as u16)
        {
            Ok(()) => {
                session.started = true;
                JNI_TRUE
            }
            Err(error) => {
                let _ = env.throw_new("java/lang/IllegalArgumentException", error.to_string());
                JNI_FALSE
            }
        }
    })
}

#[no_mangle]
pub extern "system" fn Java_com_example_audio_1player_AcousticFingerprintBridge_nativeFeed(
    mut env: JNIEnv,
    _this: JObject,
    handle: jlong,
    samples: JShortArray,
) -> jboolean {
    jni_guard!(&mut env, JNI_FALSE, {
        let length = match env.get_array_length(&samples) {
            Ok(value) => value.max(0) as usize,
            Err(error) => {
                let _ = env.throw_new("java/lang/IllegalArgumentException", error.to_string());
                return JNI_FALSE;
            }
        };
        if length == 0 {
            return JNI_TRUE;
        }
        let mut buffer = vec![0_i16; length];
        if let Err(error) = env.get_short_array_region(&samples, 0, &mut buffer) {
            let _ = env.throw_new("java/lang/IllegalArgumentException", error.to_string());
            return JNI_FALSE;
        }

        let mut guard = lock_sessions();
        let Some(session) = guard.get_mut(&(handle as u64)) else {
            let _ = env.throw_new("java/lang/IllegalStateException", "unknown session");
            return JNI_FALSE;
        };
        if !session.started || session.finished {
            let _ = env.throw_new("java/lang/IllegalStateException", "session is not running");
            return JNI_FALSE;
        }
        match session.fingerprinter.feed(&buffer) {
            Ok(()) => JNI_TRUE,
            Err(error) => {
                let _ = env.throw_new("java/lang/IllegalArgumentException", error.to_string());
                JNI_FALSE
            }
        }
    })
}

#[no_mangle]
pub extern "system" fn Java_com_example_audio_1player_AcousticFingerprintBridge_nativeFinish(
    mut env: JNIEnv,
    _this: JObject,
    handle: jlong,
) -> jstring {
    jni_guard!(&mut env, std::ptr::null_mut(), {
        let encoded = {
            let mut guard = lock_sessions();
            let Some(session) = guard.get_mut(&(handle as u64)) else {
                let _ = env.throw_new("java/lang/IllegalStateException", "unknown session");
                return std::ptr::null_mut();
            };
            if !session.started || session.finished {
                let _ = env.throw_new("java/lang/IllegalStateException", "session is not running");
                return std::ptr::null_mut();
            }
            if let Err(error) = session.fingerprinter.finish() {
                let _ = env.throw_new("java/lang/IllegalArgumentException", error.to_string());
                return std::ptr::null_mut();
            }
            session.finished = true;
            if session.fingerprinter.fingerprint().is_empty() {
                let _ = env.throw_new("java/lang/IllegalArgumentException", "fingerprint is empty");
                return std::ptr::null_mut();
            }
            session.fingerprinter.encode()
        };

        match env.new_string(encoded) {
            Ok(value) => value.into_raw(),
            Err(error) => {
                let _ = env.throw_new("java/lang/RuntimeException", error.to_string());
                std::ptr::null_mut()
            }
        }
    })
}

#[no_mangle]
pub extern "system" fn Java_com_example_audio_1player_AcousticFingerprintBridge_nativeDestroy(
    mut env: JNIEnv,
    _this: JObject,
    handle: jlong,
) {
    jni_guard!(&mut env, (), {
        lock_sessions().remove(&(handle as u64));
    })
}

#[no_mangle]
pub extern "system" fn Java_com_example_audio_1player_AcousticFingerprintBridge_nativeSimilarity(
    mut env: JNIEnv,
    _this: JObject,
    left: JString,
    right: JString,
) -> jfloat {
    jni_guard!(&mut env, 0.0, {
        let left_text = match read_string(&mut env, &left) {
            Ok(value) => value,
            Err(error) => {
                let _ = env.throw_new("java/lang/IllegalArgumentException", error);
                return 0.0;
            }
        };
        let right_text = match read_string(&mut env, &right) {
            Ok(value) => value,
            Err(error) => {
                let _ = env.throw_new("java/lang/IllegalArgumentException", error);
                return 0.0;
            }
        };
        let left_fp = match decode_fingerprint(&left_text) {
            Ok((raw, _)) => raw,
            Err(_) => return 0.0,
        };
        let right_fp = match decode_fingerprint(&right_text) {
            Ok((raw, _)) => raw,
            Err(_) => return 0.0,
        };
        similarity(&left_fp, &right_fp, DEFAULT_MAX_SHIFT) as jfloat
    })
}

#[no_mangle]
pub extern "system" fn Java_com_example_audio_1player_AcousticFingerprintBridge_nativeGroup(
    mut env: JNIEnv,
    _this: JObject,
    fingerprints: JString,
    durations_ms: JString,
    threshold: jfloat,
    max_shift: jint,
) -> jintArray {
    jni_guard!(&mut env, std::ptr::null_mut(), {
        let fingerprint_text = match read_string(&mut env, &fingerprints) {
            Ok(value) => value,
            Err(error) => {
                let _ = env.throw_new("java/lang/IllegalArgumentException", error);
                return std::ptr::null_mut();
            }
        };
        let duration_text = match read_string(&mut env, &durations_ms) {
            Ok(value) => value,
            Err(error) => {
                let _ = env.throw_new("java/lang/IllegalArgumentException", error);
                return std::ptr::null_mut();
            }
        };

        let decoded: Vec<Vec<u32>> = fingerprint_text
            .split('\n')
            .filter(|line| !line.trim().is_empty())
            .map(|line| {
                decode_fingerprint(line.trim())
                    .map(|(raw, _)| raw)
                    .unwrap_or_default()
            })
            .collect();
        let durations: Vec<i64> = duration_text
            .split(',')
            .map(|value| value.trim().parse::<i64>().unwrap_or(0))
            .collect();
        let labels = group_fingerprints(&decoded, &durations, threshold as f32, max_shift as i32);

        let array = match env.new_int_array(labels.len() as i32) {
            Ok(value) => value,
            Err(error) => {
                let _ = env.throw_new("java/lang/RuntimeException", error.to_string());
                return std::ptr::null_mut();
            }
        };
        if let Err(error) = env.set_int_array_region(&array, 0, &labels) {
            let _ = env.throw_new("java/lang/RuntimeException", error.to_string());
            return std::ptr::null_mut();
        }
        array.into_raw()
    })
}

#[no_mangle]
pub extern "system" fn Java_com_example_audio_1player_AcousticFingerprintBridge_nativeVersion(
    mut env: JNIEnv,
    _this: JObject,
) -> jstring {
    jni_guard!(&mut env, std::ptr::null_mut(), {
        let text = format!(
            "neonwave_fp {} (chromaprint-next)",
            env!("CARGO_PKG_VERSION")
        );
        match env.new_string(text) {
            Ok(value) => value.into_raw(),
            Err(_) => std::ptr::null_mut(),
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tone_sequence(seconds: u32, sample_rate: u32, notes: &[(f64, f64)]) -> Vec<i16> {
        let total = (seconds * sample_rate) as usize;
        let mut samples = vec![0_i16; total];
        for (index, &(start, frequency)) in notes.iter().enumerate() {
            let end = notes
                .get(index + 1)
                .map(|next| next.0)
                .unwrap_or(seconds as f64);
            let start_index = (start * sample_rate as f64) as usize;
            let end_index = ((end * sample_rate as f64) as usize).min(total);
            for sample_index in start_index..end_index {
                let local = (sample_index - start_index) as f64 / sample_rate as f64;
                let fade = if local < 0.02 {
                    local / 0.02
                } else if local > (end - start) - 0.02 {
                    ((end - start - local) / 0.02).max(0.0)
                } else {
                    1.0
                };
                let value = (local * frequency * std::f64::consts::TAU).sin() * fade * 0.35;
                samples[sample_index] = (value * i16::MAX as f64) as i16;
            }
        }
        samples
    }

    fn resample_linear(samples: &[i16], from: u32, to: u32) -> Vec<i16> {
        let ratio = from as f64 / to as f64;
        let length = (samples.len() as f64 / ratio) as usize;
        let mut output = Vec::with_capacity(length);
        for index in 0..length {
            let position = index as f64 * ratio;
            let base = position.floor() as usize;
            let frac = position - base as f64;
            let a = samples[base.min(samples.len() - 1)] as f64;
            let b = samples[(base + 1).min(samples.len() - 1)] as f64;
            output.push((a + (b - a) * frac).round() as i16);
        }
        output
    }

    fn progression() -> Vec<(f64, f64)> {
        vec![
            (0.0, 220.00),
            (2.5, 277.18),
            (5.0, 329.63),
            (7.5, 440.00),
            (10.0, 349.23),
            (12.5, 261.63),
            (15.0, 392.00),
            (17.5, 523.25),
            (20.0, 440.00),
            (22.5, 329.63),
            (25.0, 277.18),
            (27.5, 220.00),
        ]
    }

    fn other_progression() -> Vec<(f64, f64)> {
        vec![
            (0.0, 440.00),
            (2.5, 523.25),
            (5.0, 659.25),
            (7.5, 783.99),
            (10.0, 698.46),
            (12.5, 587.33),
            (15.0, 493.88),
            (17.5, 392.00),
            (20.0, 329.63),
            (22.5, 261.63),
            (25.0, 196.00),
            (27.5, 164.81),
        ]
    }

    #[test]
    fn fingerprint_round_trips_through_encoded_text() {
        let samples = tone_sequence(30, 44_100, &progression());
        let mut fingerprinter = Fingerprinter::new(Algorithm::default());
        fingerprinter.start(44_100, 1).unwrap();
        fingerprinter.feed(&samples).unwrap();
        fingerprinter.finish().unwrap();

        let encoded = fingerprinter.encode();
        let (decoded, algorithm) = decode_fingerprint(&encoded).unwrap();
        assert_eq!(algorithm, Algorithm::default());
        assert_eq!(decoded, fingerprinter.fingerprint());
    }

    #[test]
    fn same_recording_at_another_rate_is_similar() {
        let samples = tone_sequence(30, 44_100, &progression());
        let downsampled = resample_linear(&samples, 44_100, 22_050);

        let a = fingerprint_samples(&samples, 44_100, 1).unwrap();
        let b = fingerprint_samples(&downsampled, 22_050, 1).unwrap();
        let score = similarity(&a, &b, DEFAULT_MAX_SHIFT);

        assert!(
            score >= DEFAULT_THRESHOLD,
            "same recording should match, score={score}"
        );
    }

    #[test]
    fn different_recordings_are_not_grouped() {
        let a_samples = tone_sequence(30, 44_100, &progression());
        let b_samples = tone_sequence(30, 44_100, &other_progression());
        let a = fingerprint_samples(&a_samples, 44_100, 1).unwrap();
        let b = fingerprint_samples(&b_samples, 44_100, 1).unwrap();
        let score = similarity(&a, &b, DEFAULT_MAX_SHIFT);

        assert!(
            score < DEFAULT_THRESHOLD,
            "different recordings should not match, score={score}"
        );
    }

    #[test]
    fn grouping_keeps_same_recording_together_and_splits_others() {
        let base = tone_sequence(30, 44_100, &progression());
        let variant = resample_linear(&base, 44_100, 16_000);
        let other = tone_sequence(30, 44_100, &other_progression());

        let fingerprints = vec![
            fingerprint_samples(&base, 44_100, 1).unwrap(),
            fingerprint_samples(&variant, 16_000, 1).unwrap(),
            fingerprint_samples(&other, 44_100, 1).unwrap(),
        ];
        let labels = group_fingerprints(
            &fingerprints,
            &[30_000, 30_000, 30_000],
            DEFAULT_THRESHOLD,
            DEFAULT_MAX_SHIFT,
        );

        assert_eq!(labels[0], labels[1]);
        assert_ne!(labels[0], labels[2]);
    }

    #[test]
    fn duration_prefilter_rejects_very_different_lengths() {
        assert!(!duration_compatible(30_000, 90_000));
        assert!(duration_compatible(30_000, 32_000));
        assert!(duration_compatible(0, 90_000));
    }

    #[test]
    fn empty_or_broken_fingerprints_are_ignored() {
        let labels = group_fingerprints(
            &[Vec::new(), vec![1, 2, 3], Vec::new()],
            &[0, 0, 0],
            DEFAULT_THRESHOLD,
            DEFAULT_MAX_SHIFT,
        );
        assert_eq!(labels[0], -1);
        assert!(labels[1] >= 0);
        assert_eq!(labels[2], -1);
    }
}
