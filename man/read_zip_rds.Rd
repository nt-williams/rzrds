\name{read_zip_rds}
\alias{read_zip_rds}
\title{Read serialized R objects from a ZIP archive}
\usage{read_zip_rds(tar, threads = NULL, progress = TRUE)}
\arguments{
\item{tar}{A single path to a ZIP archive, not a tar archive. The name is retained for compatibility.}
\item{threads}{Number of decompression workers. \code{NULL} uses available parallelism capped at eight. Use \code{1L} to minimize working memory.}
\item{progress}{Whether to signal progress through \pkg{progressr}. Use \code{progressr::with_progress()} to display it in scripts.}
}
\value{An unnamed list, in ZIP entry order, with one object per non-directory entry. Empty archives return \code{list()}.}
\description{Rust reads and decompresses archive members in parallel. R's native deserializer reconstructs objects on the main thread, preserving classes, attributes, and serialization behavior.}
\details{
Stored and deflated ZIP members containing gzip-compressed or uncompressed RDS data are supported, including serialization versions 2 and 3 and ASCII serialization. Directory entries are skipped. Every other entry must contain RDS data; filenames are not filtered by extension.

Members are never extracted to disk. Up to \code{threads} serialized objects are buffered at once, in addition to the returned R objects. Large members may require substantial memory; use fewer workers to reduce peak memory. R deserialization remains serial. Speedups depend on archive size, compression, storage, and available cores. Interrupts are checked between objects and batches; an in-flight decompression batch must finish first.

Duplicate member names, inner bzip2/xz compression, encrypted ZIP entries, and ZIP methods other than stored/deflate are unsupported. Corrupt or non-RDS members stop the read. Resources are released on exit.
}
\examples{
# Given a ZIP archive containing files written by saveRDS():
# objects <- read_zip_rds("results.zip")
# objects <- read_zip_rds(tar = "results.zip", threads = 4L, progress = FALSE)
}
