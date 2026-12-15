# rzrds

`rzrds` is a faster, packaged version of
[Nicholas Williams's original `read_zip_rds()` gist](https://gist.github.com/nt-williams/3afb56f503c7f98077722baf9c7eb644).
That gist is the inspiration and starting point for this package: read each
RDS object from a ZIP archive and return a list.

The package keeps that simple purpose, using Rust to read and decompress archive
members in parallel while R reconstructs the objects.

```r
objects <- rzrds::read_zip_rds("results.zip")
objects <- rzrds::read_zip_rds(zip = "results.zip", threads = 4L, progress = FALSE)

progressr::with_progress({
  objects <- rzrds::read_zip_rds("results.zip")
})
```

The result is an **unnamed list in ZIP entry order**, matching the gist's
`purrr::map()` implementation. Directory entries are skipped, empty archives
return `list()`, and `NULL` objects retain their list positions. Every file entry
must contain RDS data; files are not selected by extension. The `zip` argument
replaces the gist's `tar` argument to make the expected archive format explicit.

## Install from source

Install R (>= 4.0), the platform's R compilation tools, and Rust (>= 1.89) from
<https://rustup.rs>. The build looks for Cargo on PATH, then in `CARGO_HOME`,
`~/.cargo`, and Windows' `USERPROFILE` directory. You can also set the `CARGO`
environment variable to the full path of its executable. Then, from this directory:

```r
install.packages("progressr")
install.packages(".", repos = NULL, type = "source")
```

A C compiler and GNU make are required (Xcode Command Line Tools on macOS,
Rtools on Windows, or the usual R development tools on Linux). On x86-64 Windows,
also run `rustup target add x86_64-pc-windows-gnu`; Rtools must be on PATH.
The first source build downloads the Rust dependencies locked in
`src/rust/Cargo.lock`. Rust is not needed to use a compiled R binary package.

To install the development version directly from GitHub, after setting up the
same compilation tools:

```r
install.packages("remotes")
remotes::install_github("nt-williams/rzrds")
```

## How it works

Rust keeps independent ZIP readers open and decompresses members in parallel
using Rayon and flate2's zlib-rs backend. A small C bridge passes the decoded
buffers directly to R's native deserializer, without temporary files, R
connections, or an intermediate R raw-vector copy. R objects are created only
on R's main thread. Classes, attributes, environments, and R's own serialization
semantics are preserved.

The default uses available parallelism capped at eight workers. At most one
batch of `threads` decoded members is buffered, and each buffer is released
after deserialization. The returned objects still need to fit in RAM; large
members can also need substantial temporary memory. Use `threads = 1L` for lower
memory use. Decompression batches must finish before an interrupt is handled.
Resources are released on success, errors, and interrupts.

Supported: stored/deflated ZIP entries, gzip-compressed or uncompressed RDS,
serialization versions 2 and 3, binary and ASCII serialization, nested paths,
and Unicode filenames. Duplicate member names are rejected to avoid silently
losing objects. No member is extracted to disk. Inner bzip2/xz,
encrypted ZIPs, and other ZIP compression methods are unsupported, consistent
with the original function's gzip-focused input format.

RDS deserialization remains serial. Performance depends on the workload;
parallel decompression is most useful for multiple large compressed members.
Small archives can be dominated by worker startup costs.

## Measured performance

On an Apple Silicon Mac with 14 logical cores and R 4.5.2, the default eight
workers gave the following results. Values are median elapsed seconds from
five runs per reader, in randomized order, after warm-up and equality checks.
These are synthetic, warm-cache workloads, not guarantees for other archives.

| Workload | Original gist | Rust, 1 worker | Rust, default | Default speedup |
| --- | ---: | ---: | ---: | ---: |
| 200 gzip RDS files, 500 rows each (1.48 MiB ZIP) | 0.102 | 0.009 | 0.007 | 14.6x |
| 16 gzip RDS files, 250,000 rows each (54.57 MiB ZIP) | 0.253 | 0.319 | 0.106 | 2.4x |
| 16 plain RDS files, ZIP-compressed (53.86 MiB ZIP) | 0.194 | 0.244 | 0.092 | 2.1x |

The one-worker configuration was slower on the large workloads; it is useful
when memory is the priority. Run `Rscript benchmarks/read_zip_rds.R` to reproduce
the comparison against an unchanged copy of the linked gist.

## Validation

The macOS build passes 108 R test assertions and five Rust unit tests, plus
strict Clippy lint checks. `R CMD check --no-manual` completes with no errors
and one compiled-code warning for an `abort` symbol linked from Rust's standard
runtime. Ordinary backend panics are caught before crossing the C boundary;
Rust runtime abort paths remain linked. This warning is not suppressed, and CI
reports warnings while failing on errors. The CI matrix includes Linux, Windows,
and Intel macOS; local checks use Apple Silicon.

## Development

```sh
cargo test --manifest-path src/rust/Cargo.toml --locked
Rscript -e 'devtools::test()'
R CMD build .
R CMD check --no-manual rzrds_0.1.0.tar.gz
Rscript benchmarks/read_zip_rds.R
```

The benchmark verifies equality against the original gist before timing it,
and compares one worker with the default worker count. Install `purrr` and
`zip` to run it. R allocation measurements do not include Rust-owned buffers.
