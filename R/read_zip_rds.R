#' Read serialized R objects from a ZIP archive
#'
#' Rust reads ZIP members and decompresses gzip data in parallel. R's native
#' deserializer reconstructs the objects on the main R thread, preserving RDS
#' classes, attributes, and serialization behavior.
#'
#' @param tar A single path to a ZIP archive (despite the argument name, this is
#'   not a tar archive). Retained for compatibility with the original function.
#' @param threads Number of decompression workers. `NULL` uses the available
#'   parallelism, capped at eight workers. Use `1L` to minimize working memory.
#' @param progress Whether to signal progress through \pkg{progressr}. Use
#'   `progressr::with_progress()` to display progress in scripts.
#' @return An unnamed list, in ZIP entry order, with one object per non-directory
#'   entry. An empty archive returns `list()`.
#' @details Stored and deflated ZIP members containing gzip-compressed or
#'   uncompressed RDS data are supported, including serialization versions 2 and
#'   3 and ASCII serialization. Directory entries are skipped. All other entries
#'   must contain RDS data; entries are not filtered by filename extension.
#'
#'   Members are never extracted to disk. Up to `threads` serialized objects are
#'   buffered at once, in addition to the returned R objects. Large members may
#'   require substantial memory; use fewer workers to reduce peak memory.
#'   R deserialization remains serial. Speedups depend on archive size,
#'   compression, storage, and available cores. Interrupts are checked between
#'   objects and batches; an in-flight decompression batch must finish first.
#'
#'   Duplicate member names, inner bzip2/xz compression, encrypted ZIP entries, and ZIP compression
#'   methods other than stored/deflate are not supported. A corrupt or non-RDS
#'   member stops the read, with resources released on exit.
#' @examples
#' # Given a ZIP archive containing files written by saveRDS():
#' # objects <- read_zip_rds("results.zip")
#' # objects <- read_zip_rds(tar = "results.zip", threads = 4L, progress = FALSE)
#' @export
read_zip_rds <- function(tar, threads = NULL, progress = TRUE) {
  if (!is.character(tar) || length(tar) != 1L || is.na(tar) || !nzchar(tar)) {
    stop("`tar` must be a single non-empty path to a ZIP archive.", call. = FALSE)
  }
  if (!is.null(threads) &&
      (!is.numeric(threads) || is.complex(threads) || length(threads) != 1L || is.na(threads) ||
       !is.finite(threads) || threads < 1 || threads > .Machine$integer.max ||
       threads != floor(threads))) {
    stop("`threads` must be NULL or a positive integer.", call. = FALSE)
  }
  if (!is.logical(progress) || length(progress) != 1L || is.na(progress)) {
    stop("`progress` must be TRUE or FALSE.", call. = FALSE)
  }
  tar <- normalizePath(path.expand(tar), winslash = "/", mustWork = TRUE)
  if (dir.exists(tar)) stop("`tar` must be a file, not a directory.", call. = FALSE)
  reader <- .Call(C_rzrds_open, enc2utf8(tar),
                  if (is.null(threads)) 0L else as.integer(threads))
  on.exit(.Call(C_rzrds_close, reader), add = TRUE)
  n <- attr(reader, "count", exact = TRUE)
  p <- if (progress && n > 0) progressr::progressor(steps = n) else NULL
  .Call(C_rzrds_read, reader, p)
}
