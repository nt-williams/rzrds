//! Rust owns I/O, decompression, and buffers. No R API is called from Rust.
use flate2::read::MultiGzDecoder;
use rayon::prelude::*;
use std::ffi::{c_char, CStr, CString};
use std::fs::File;
use std::io::{BufRead, BufReader, Read};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::ptr;
use zip::ZipArchive;

type Archive = ZipArchive<BufReader<File>>;
type Fallible<T> = Result<T, String>;

struct Entry {
    index: usize,
    name: CString,
}

struct State {
    archives: Vec<Archive>,
    pool: Option<rayon::ThreadPool>,
    entries: Vec<Entry>,
    position: usize,
    batch_start: usize,
    batch: Vec<Vec<u8>>,
}

pub struct Reader {
    state: Option<State>,
    error: CString,
}

fn message(s: impl AsRef<str>) -> CString {
    CString::new(s.as_ref().replace('\0', "\\0")).expect("NUL characters replaced")
}

fn archive(path: &str) -> Fallible<Archive> {
    let file = File::open(path).map_err(|e| format!("Cannot open ZIP archive: {e}"))?;
    ZipArchive::new(BufReader::new(file)).map_err(|e| format!("Invalid ZIP archive: {e}"))
}

impl State {
    fn open(path: &str, requested: usize) -> Fallible<Self> {
        let first = archive(path)?;
        if first.has_duplicate_names() {
            return Err("ZIP archive contains duplicate member names".into());
        }
        let mut entries = Vec::new();
        for index in 0..first.len() {
            // Metadata access avoids seeking through every local file header.
            let member = first.by_index_data(index).map_err(|e| e.to_string())?;
            if !member.is_dir() {
                entries.push(Entry {
                    index,
                    name: message(member.name().map_err(|e| e.to_string())?),
                });
            }
        }
        let threads = if requested == 0 {
            std::thread::available_parallelism()
                .map_or(1, usize::from)
                .min(8)
        } else {
            requested
        }
        .min(entries.len().max(1));
        let mut archives = vec![first];
        for _ in 1..threads {
            // Independent handles: File::try_clone would share the seek position.
            archives.push(archive(path)?);
        }
        let pool = if threads > 1 {
            Some(
                rayon::ThreadPoolBuilder::new()
                    .num_threads(threads)
                    .build()
                    .map_err(|e| format!("Cannot start decompression workers: {e}"))?,
            )
        } else {
            None
        };
        Ok(Self {
            archives,
            pool,
            entries,
            position: 0,
            batch_start: 0,
            batch: Vec::new(),
        })
    }

    fn next(&mut self) -> Fallible<usize> {
        self.batch.clear();
        self.batch_start = self.position;
        let end = (self.position + self.archives.len()).min(self.entries.len());
        let entries = &self.entries[self.position..end];
        let decode = |archive: &mut Archive, entry: &Entry| {
            decode_member(archive, entry.index)
                .map_err(|e| format!("ZIP entry '{}': {e}", entry.name.to_string_lossy()))
        };
        self.batch = if let Some(pool) = &self.pool {
            pool.install(|| {
                self.archives
                    .par_iter_mut()
                    .zip(entries.par_iter())
                    .map(|(archive, entry)| decode(archive, entry))
                    .collect::<Fallible<Vec<_>>>()
            })?
        } else {
            entries
                .iter()
                .map(|entry| decode(&mut self.archives[0], entry))
                .collect::<Fallible<Vec<_>>>()?
        };
        self.position = end;
        Ok(self.batch.len())
    }
}

fn decode_member(archive: &mut Archive, index: usize) -> Fallible<Vec<u8>> {
    let member = archive.by_index(index).map_err(|e| e.to_string())?;
    let mut input = BufReader::new(member);
    let header = input.fill_buf().map_err(|e| e.to_string())?;
    let gzip = header.starts_with(&[0x1f, 0x8b]);
    if header.starts_with(b"BZh") || header.starts_with(&[0xfd, b'7', b'z', b'X', b'Z', 0]) {
        return Err(
            "inner RDS compression must be gzip or uncompressed (bzip2/xz is unsupported)".into(),
        );
    }
    let mut output = Vec::new();
    if gzip {
        MultiGzDecoder::new(input).read_to_end(&mut output)
    } else {
        input.read_to_end(&mut output)
    }
    .map_err(|e| format!("decompression failed: {e}"))?;
    Ok(output)
}

// All entry points are called only by the registered C bridge. Error-producing
// operations catch panics before crossing the ABI. R errors occur after Rust
// returns, so R's longjmp never skips Rust destructors.
/// # Safety
/// Called by the C bridge with live Reader pointers and valid argument buffers.
/// Reader access must be exclusive and no buffer may outlive its batch.
#[no_mangle]
pub unsafe extern "C" fn rzrds_rs_open(path: *const c_char, threads: usize) -> *mut Reader {
    let result = catch_unwind(AssertUnwindSafe(|| {
        let path = CStr::from_ptr(path).to_str().map_err(|e| e.to_string())?;
        State::open(path, threads)
    }));
    let (state, error) = match result {
        Ok(Ok(state)) => (Some(state), message("")),
        Ok(Err(error)) => (None, message(error)),
        Err(_) => (None, message("Rust panicked while opening ZIP archive")),
    };
    Box::into_raw(Box::new(Reader { state, error }))
}

/// # Safety
/// Called by the C bridge with live Reader pointers and valid argument buffers.
/// Reader access must be exclusive and no buffer may outlive its batch.
#[no_mangle]
pub unsafe extern "C" fn rzrds_rs_error(reader: *const Reader) -> *const c_char {
    (*reader).error.as_ptr()
}

/// # Safety
/// Called by the C bridge with live Reader pointers and valid argument buffers.
/// Reader access must be exclusive and no buffer may outlive its batch.
#[no_mangle]
pub unsafe extern "C" fn rzrds_rs_count(reader: *const Reader) -> usize {
    (*reader).state.as_ref().map_or(0, |s| s.entries.len())
}

/// # Safety
/// Called by the C bridge with live Reader pointers and valid argument buffers.
/// Reader access must be exclusive and no buffer may outlive its batch.
#[no_mangle]
pub unsafe extern "C" fn rzrds_rs_next(reader: *mut Reader) -> usize {
    let reader = &mut *reader;
    let result = catch_unwind(AssertUnwindSafe(|| {
        reader
            .state
            .as_mut()
            .ok_or_else(|| "Reader is not open".to_string())?
            .next()
    }));
    match result {
        Ok(Ok(n)) => n,
        Ok(Err(e)) => {
            reader.error = message(e);
            0
        }
        Err(_) => {
            reader.error = message("Rust panicked while decoding ZIP entries");
            0
        }
    }
}

/// # Safety
/// Called by the C bridge with live Reader pointers and valid argument buffers.
/// Reader access must be exclusive and no buffer may outlive its batch.
#[no_mangle]
pub unsafe extern "C" fn rzrds_rs_buffer(
    reader: *const Reader,
    index: usize,
    len: *mut usize,
) -> *const u8 {
    if let Some(data) = (*reader).state.as_ref().and_then(|s| s.batch.get(index)) {
        *len = data.len();
        data.as_ptr()
    } else {
        *len = 0;
        ptr::null()
    }
}

/// # Safety
/// Called by the C bridge with live Reader pointers and valid argument buffers.
/// Reader access must be exclusive and no buffer may outlive its batch.
#[no_mangle]
pub unsafe extern "C" fn rzrds_rs_name(reader: *const Reader, index: usize) -> *const c_char {
    (*reader)
        .state
        .as_ref()
        .and_then(|s| s.entries.get(s.batch_start + index))
        .map_or(c"unknown".as_ptr(), |e| e.name.as_ptr())
}

/// # Safety
/// Called by the C bridge with live Reader pointers and valid argument buffers.
/// Reader access must be exclusive and no buffer may outlive its batch.
#[no_mangle]
pub unsafe extern "C" fn rzrds_rs_release(reader: *mut Reader, index: usize) {
    if let Some(data) = (*reader)
        .state
        .as_mut()
        .and_then(|s| s.batch.get_mut(index))
    {
        *data = Vec::new();
    }
}

/// # Safety
/// Called by the C bridge with live Reader pointers and valid argument buffers.
/// Reader access must be exclusive and no buffer may outlive its batch.
#[no_mangle]
pub unsafe extern "C" fn rzrds_rs_close(reader: *mut Reader) {
    if !reader.is_null() {
        drop(Box::from_raw(reader));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use flate2::{write::GzEncoder, Compression};
    use std::io::Write;
    use std::path::PathBuf;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use zip::{write::SimpleFileOptions, CompressionMethod, ZipWriter};

    static COUNTER: AtomicUsize = AtomicUsize::new(0);
    struct Fixture(PathBuf);
    impl Fixture {
        fn new(members: &[(&str, Vec<u8>)]) -> Self {
            let path = std::env::temp_dir().join(format!(
                "rzrds-{}-{}.zip",
                std::process::id(),
                COUNTER.fetch_add(1, Ordering::Relaxed)
            ));
            let mut writer = ZipWriter::new(File::create(&path).unwrap());
            for (name, bytes) in members {
                if name.ends_with('/') {
                    writer
                        .add_directory(*name, SimpleFileOptions::default())
                        .unwrap();
                } else {
                    writer
                        .start_file(
                            *name,
                            SimpleFileOptions::default()
                                .compression_method(CompressionMethod::Deflated),
                        )
                        .unwrap();
                    writer.write_all(bytes).unwrap();
                }
            }
            writer.finish().unwrap();
            Self(path)
        }
        fn path(&self) -> &str {
            self.0.to_str().unwrap()
        }
    }
    impl Drop for Fixture {
        fn drop(&mut self) {
            let _ = std::fs::remove_file(&self.0);
        }
    }
    fn gzip(bytes: &[u8]) -> Vec<u8> {
        let mut encoder = GzEncoder::new(Vec::new(), Compression::default());
        encoder.write_all(bytes).unwrap();
        encoder.finish().unwrap()
    }

    #[test]
    fn batches_keep_order_and_skip_directories() {
        let fixture = Fixture::new(&[
            ("dir/", vec![]),
            ("z.rds", gzip(b"first")),
            ("dir/a.rds", b"second".to_vec()),
            ("last", gzip(b"third")),
        ]);
        for threads in [1, 2, 8] {
            let mut state = State::open(fixture.path(), threads).unwrap();
            let mut result = Vec::new();
            while state.next().unwrap() != 0 {
                result.extend(state.batch.clone());
            }
            assert_eq!(
                result,
                vec![b"first".to_vec(), b"second".to_vec(), b"third".to_vec()]
            );
        }
    }

    #[test]
    fn concatenated_gzip_members_are_decoded() {
        let data = [gzip(b"first"), gzip(b"second")].concat();
        let fixture = Fixture::new(&[("x", data)]);
        let mut state = State::open(fixture.path(), 1).unwrap();
        state.next().unwrap();
        assert_eq!(state.batch[0], b"firstsecond");
    }

    #[test]
    fn gzip_checksum_failure_names_the_entry() {
        let mut data = gzip(b"payload");
        let end = data.len();
        data[end - 8] ^= 1;
        let fixture = Fixture::new(&[("bad.rds", data)]);
        let mut state = State::open(fixture.path(), 1).unwrap();
        let error = state.next().unwrap_err();
        assert!(error.contains("bad.rds"));
        assert!(error.contains("decompression failed"));
    }

    #[test]
    fn duplicate_names_are_rejected() {
        let fixture = Fixture::new(&[("a.rds", vec![1]), ("b.rds", vec![2])]);
        let mut bytes = std::fs::read(&fixture.0).unwrap();
        for i in 0..bytes.len() - 4 {
            if &bytes[i..i + 5] == b"b.rds" {
                bytes[i] = b'a';
            }
        }
        std::fs::write(&fixture.0, bytes).unwrap();
        assert!(State::open(fixture.path(), 1)
            .err()
            .unwrap()
            .contains("duplicate"));
    }

    #[test]
    fn empty_archive_has_no_batches() {
        let fixture = Fixture::new(&[]);
        let mut state = State::open(fixture.path(), 4).unwrap();
        assert_eq!(state.entries.len(), 0);
        assert_eq!(state.next().unwrap(), 0);
    }
}
