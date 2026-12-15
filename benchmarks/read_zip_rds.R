# Run after installing rzrds. RZRDS_BENCH_SCALE can shrink/grow the fixtures.
stopifnot(requireNamespace("rzrds"), requireNamespace("zip"), requireNamespace("purrr"))
original <- function(tar) {
  files <- unzip(tar, list = TRUE)$Name
  p <- progressr::progressor(along = 1:length(files))
  purrr::map(files, function(file) {
    p()
    con <- gzcon(unz(tar, file))
    x <- readRDS(con)
    close(con)
    x
  })
}
scale <- as.numeric(Sys.getenv("RZRDS_BENCH_SCALE", "1"))
stopifnot(is.finite(scale), scale > 0)
set.seed(42)
run_case <- function(label, n, rows, compress) {
  root <- tempfile(); dir.create(root)
  on.exit(unlink(root, recursive = TRUE))
  files <- sprintf("%04d.rds", seq_len(n))
  for (file in files) {
    x <- data.frame(a = rnorm(rows), b = runif(rows), group = sample.int(100, rows, TRUE))
    saveRDS(x, file.path(root, file), compress = compress)
  }
  path <- file.path(root, "data.zip")
  zip::zipr(path, files, root = root)
  readers <- list(original = function() original(path),
                  rust_1 = function() rzrds::read_zip_rds(path, threads = 1L),
                  rust_auto = function() rzrds::read_zip_rds(path))
  expected <- readers$original()
  stopifnot(identical(expected, readers$rust_1()), identical(expected, readers$rust_auto()))
  rm(expected)
  timings <- matrix(NA_real_, nrow = 5L, ncol = length(readers), dimnames = list(NULL, names(readers)))
  for (iteration in seq_len(nrow(timings))) {
    for (name in sample(names(readers))) {
      gc()
      timings[iteration, name] <- system.time(invisible(readers[[name]]()))[["elapsed"]]
    }
  }
  medians <- apply(timings, 2, median)
  data.frame(case = label, files = n, rows_each = rows,
             zip_mb = file.info(path)$size / 1024^2, reader = names(medians),
             median_seconds = unname(medians), speedup = unname(medians["original"] / medians))
}
results <- do.call(rbind, list(
  run_case("many small gzip RDS", 200L, max(10L, as.integer(500 * scale)), TRUE),
  run_case("large gzip RDS", 16L, max(100L, as.integer(250000 * scale)), TRUE),
  run_case("ZIP-compressed plain RDS", 16L, max(100L, as.integer(250000 * scale)), FALSE)
))
print(results, row.names = FALSE, digits = 3)
cat("\nR:", R.version.string, "\nPlatform:", R.version$platform,
    "\nLogical cores:", parallel::detectCores(), "\n")
