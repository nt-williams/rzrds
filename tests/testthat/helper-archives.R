make_archive <- function(objects, compress = TRUE, version = 3L,
                         ascii = FALSE, zip_level = 6L, names = NULL) {
  root <- tempfile("rzrds-fixture-")
  dir.create(root)
  on.exit(unlink(root, recursive = TRUE))
  if (is.null(names)) names <- sprintf("%03d.rds", seq_along(objects))
  for (i in seq_along(objects)) {
    path <- file.path(root, names[[i]])
    dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
    saveRDS(objects[[i]], path, compress = compress, version = version, ascii = ascii)
  }
  out <- tempfile(fileext = ".zip")
  zip::zip(out, files = names, root = root, mode = "mirror",
           compression_level = zip_level, include_directories = TRUE)
  out
}

reference_reader <- function(path) {
  files <- utils::unzip(path, list = TRUE)$Name
  lapply(files[!endsWith(files, "/")], function(file) {
    con <- gzcon(unz(path, file, open = "rb"))
    on.exit(close(con))
    readRDS(con)
  })
}
