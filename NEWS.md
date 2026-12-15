# rzrds 0.1.0

* Initial single-function package with parallel Rust ZIP/gzip decoding and
  native R deserialization.
* Preserves archive order and progressr integration, skips directory entries,
  and handles empty archives and errors without leaving open readers.
* Names the archive argument `zip` to reflect the supported format, and credits
  the original `read_zip_rds()` gist in the README.
* Links the Windows Synchronization library required by Rust threading, fixing
  package installation with current Rust and Rtools.
* Finds Cargo in standard Rust installation directories when it is missing
  from the R session's PATH, and supports an explicit `CARGO` override.
