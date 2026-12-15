test_that("only read_zip_rds is exported", {
  expect_identical(getNamespaceExports("rzrds"), "read_zip_rds")
})

test_that("objects, attributes, NULLs, and order survive across batches", {
  objects <- list(NULL, 1:100, c(NA_real_, NaN, Inf, -Inf),
                  c(TRUE, FALSE, NA), as.raw(0:255), c(1+2i, NA_complex_),
                  c("hello", "caf\u00e9", NA_character_),
                  factor(c("b", "a", NA)),
                  data.frame(x = 1:3, y = c("a", "b", "c")),
                  as.Date(c("2020-01-01", NA)),
                  as.POSIXct("2020-01-01", tz = "UTC"),
                  structure(matrix(1:6, 2), note = "custom"),
                  list(a = NULL, nested = list(x = 7)), NULL)
  for (compress in list(TRUE, FALSE)) {
    for (version in c(2L, 3L)) {
      path <- make_archive(objects, compress = compress, version = version)
      for (workers in list(1L, 2L, 4L, NULL, 100L)) {
        actual <- read_zip_rds(zip = path, threads = workers, progress = FALSE)
        expect_identical(actual, objects)
        expect_identical(actual, reference_reader(path))
      }
      unlink(path)
    }
  }
})

test_that("ASCII and stored ZIP entries are supported", {
  for (ascii in c(TRUE, FALSE)) {
    path <- make_archive(list(pi, list(a = NA, b = "text")), ascii = ascii, zip_level = 0L)
    expect_identical(read_zip_rds(path, progress = FALSE), reference_reader(path))
    unlink(path)
  }
})

test_that("R reference semantics, closures, and S4 objects are preserved", {
  e <- new.env(parent = emptyenv())
  e$x <- 42L
  e$self <- e
  f <- local({ k <- 3; function(x) x + k })
  objects <- list(list(a = e, b = e), f)
  path <- make_archive(objects)
  result <- read_zip_rds(path, progress = FALSE)
  expect_identical(result[[1]]$a, result[[1]]$b)
  expect_identical(result[[1]]$a$self, result[[1]]$a)
  expect_identical(result[[1]]$a$x, 42L)
  expect_equal(result[[2]](2), 5)
  unlink(path)
  methods::setClass("rzrds_test_class", slots = c(x = "numeric"))
  on.exit(methods::removeClass("rzrds_test_class"))
  object <- methods::new("rzrds_test_class", x = 2)
  path <- make_archive(list(object))
  expect_identical(read_zip_rds(path, progress = FALSE), list(object))
  unlink(path)
})

test_that("nested members, Unicode paths, and non-rds filenames work", {
  path <- make_archive(list(1L, 2L, 3L), names = c("z.rds", "nested/a.rds", "other.bin"))
  expect_identical(read_zip_rds(path, progress = FALSE), list(1L, 2L, 3L))
  unicode_path <- paste0(path, "-caf\u00e9.zip")
  expect_true(file.rename(path, unicode_path))
  expect_identical(read_zip_rds(unicode_path, progress = FALSE), list(1L, 2L, 3L))
  unlink(unicode_path)
})

test_that("directory entries and empty archives are handled", {
  root <- tempfile(); dir.create(root)
  dir.create(file.path(root, "folder"))
  saveRDS(42L, file.path(root, "folder", "x.rds"))
  path <- tempfile(fileext = ".zip")
  zip::zip(path, files = "folder", root = root, mode = "mirror", include_directories = TRUE)
  expect_identical(read_zip_rds(path, progress = FALSE), list(42L))
  unlink(file.path(root, "folder", "x.rds"))
  unlink(path)
  zip::zip(path, files = "folder", root = root, mode = "mirror", include_directories = TRUE)
  expect_identical(read_zip_rds(path), list())
  unlink(c(root, path), recursive = TRUE)
  path <- tempfile(fileext = ".zip")
  writeBin(as.raw(c(0x50, 0x4b, 0x05, 0x06, rep(0, 18))), path)
  expect_identical(read_zip_rds(path), list())
  unlink(path)
})

test_that("invalid arguments and invalid archives fail clearly", {
  for (path in list(NULL, character(), NA_character_, "", 1, c("a", "b"))) {
    expect_error(read_zip_rds(path), "`zip`")
  }
  for (threads in list(0, -1, 1.5, NA, Inf, "2", c(1, 2), 2^32, numeric(), 1+1i)) {
    expect_error(read_zip_rds("unused", threads = threads), "threads")
  }
  for (progress in list(NULL, NA, 1, "yes", c(TRUE, FALSE))) {
    expect_error(read_zip_rds("unused", progress = progress), "progress")
  }
  expect_error(read_zip_rds(tempdir()), "directory")
  expect_error(read_zip_rds(tempfile()))
  path <- tempfile(); writeLines("not a ZIP", path)
  expect_error(read_zip_rds(path), "ZIP")
  unlink(path)
})

test_that("corrupt members name the failed entry and release resources", {
  root <- tempfile(); dir.create(root)
  path <- tempfile(fileext = ".zip")
  before <- nrow(showConnections(all = TRUE))
  for (payload in list(charToRaw("not an RDS"), raw(), serialize(1:10, NULL)[1:15])) {
    writeBin(payload, file.path(root, "broken.rds"))
    zip::zipr(path, "broken.rds", root = root)
    for (i in 1:3) expect_error(read_zip_rds(path), "broken.rds")
    expect_equal(nrow(showConnections(all = TRUE)), before)
    expect_equal(unlink(path), 0L)
  }
  saveRDS(1:10, file.path(root, "broken.rds"))
  bytes <- readBin(file.path(root, "broken.rds"), "raw", n = 10000)
  bytes[length(bytes)] <- as.raw(bitwXor(as.integer(bytes[length(bytes)]), 1L))
  writeBin(bytes, file.path(root, "broken.rds"))
  zip::zipr(path, "broken.rds", root = root)
  expect_error(read_zip_rds(path), "broken.rds.*decompression")
  unlink(c(root, path), recursive = TRUE)
  good <- make_archive(list(1L))
  expect_identical(read_zip_rds(good), list(1L))
  unlink(good)
})

test_that("unsupported inner compression reports the member", {
  for (compression in c("bzip2", "xz")) {
    path <- make_archive(list(1:3), compress = compression)
    expect_error(read_zip_rds(path), "001.rds.*bzip2/xz")
    unlink(path)
  }
})

test_that("progress can be enabled or disabled", {
  path <- make_archive(list(1L, NULL, 3L))
  expect_identical(progressr::with_progress(read_zip_rds(path), enable = TRUE), list(1L, NULL, 3L))
  expect_identical(read_zip_rds(path, progress = FALSE), list(1L, NULL, 3L))
  unlink(path)
})


test_that("duplicate ZIP names fail instead of silently losing objects", {
  path <- make_archive(list(1L, 2L), names = c("a.rds", "b.rds"))
  bytes <- readBin(path, "raw", n = file.info(path)$size)
  needle <- charToRaw("b.rds")
  for (i in seq_len(length(bytes) - length(needle) + 1L)) {
    if (identical(bytes[i + seq_along(needle) - 1L], needle)) bytes[i] <- charToRaw("a")
  }
  writeBin(bytes, path)
  expect_error(read_zip_rds(path), "duplicate")
  unlink(path)
})

test_that("ZIP checksum failures are detected", {
  path <- make_archive(list(1:3), compress = FALSE, zip_level = 0L)
  bytes <- readBin(path, "raw", n = file.info(path)$size)
  needle <- as.raw(c(0x50, 0x4b, 0x01, 0x02))
  for (i in seq_len(length(bytes) - 20L)) {
    if (identical(bytes[i + 0:3], needle)) {
      # Corrupt the CRC32 in the central directory, keeping all offsets valid.
      bytes[i + 16L] <- as.raw(bitwXor(as.integer(bytes[i + 16L]), 1L))
    }
  }
  writeBin(bytes, path)
  expect_error(read_zip_rds(path), "001.rds")
  unlink(path)
})

test_that("progress reports each object and callback errors close the reader", {
  path <- make_archive(list(1L, NULL, 3L, 4L, NULL))
  updates <- 0L
  testthat::local_mocked_bindings(
    progressor = function(steps) {
      expect_equal(steps, 5)
      function(...) updates <<- updates + 1L
    }, .package = "progressr"
  )
  expect_identical(read_zip_rds(path, threads = 2L), list(1L, NULL, 3L, 4L, NULL))
  expect_identical(updates, 5L)
  read_zip_rds(path, progress = FALSE)
  expect_identical(updates, 5L)
  testthat::local_mocked_bindings(
    progressor = function(...) function(...) stop("progress callback failed"),
    .package = "progressr"
  )
  expect_error(read_zip_rds(path), "progress callback failed")
  expect_identical(read_zip_rds(path, progress = FALSE), list(1L, NULL, 3L, 4L, NULL))
  expect_equal(unlink(path), 0L)
})
