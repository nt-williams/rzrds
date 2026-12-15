# rzrds 0.1.0

* Initial single-function package with parallel Rust ZIP/gzip decoding and
  native R deserialization.
* Preserves archive order and progressr integration, skips directory entries,
  and handles empty archives and errors without leaving open readers.
