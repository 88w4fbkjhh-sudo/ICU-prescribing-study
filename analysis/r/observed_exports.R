# Shared input checks for the aggregate BigQuery exports used in the two figures.
species <- c("TOTAL", "E. coli", "K. pneumoniae")

read_export <- function(path, key, keys, counts, decimals = character(),
                        nullable = character(), flags = character()) {
  data <- read.csv(path, colClasses = "character", check.names = FALSE, fill = FALSE,
                   fileEncoding = "UTF-8-BOM", na.strings = c("", "null", "NULL"))
  required <- c(key, counts, decimals, flags)
  missing <- setdiff(required, names(data))
  if (length(missing)) stop(basename(path), " is missing column(s): ", paste(missing, collapse = ", "))
  if (anyDuplicated(names(data))) stop(basename(path), " has duplicate column names")
  if (anyDuplicated(data[[key]]) || !setequal(data[[key]], keys)) {
    stop(basename(path), " must contain exactly one row for each expected ", key)
  }
  data <- data[match(keys, data[[key]]), required, drop = FALSE]
  for (field in c(counts, decimals)) {
    raw <- data[[field]]
    values <- suppressWarnings(as.numeric(raw))
    invalid <- !is.finite(values) & !(is.na(raw) & field %in% nullable)
    if (field %in% counts) invalid <- invalid | (!is.na(values) & (values < 0 | values != floor(values)))
    if (any(invalid)) stop(basename(path), ": invalid ", field, " for ", paste(data[[key]][invalid], collapse = ", "))
    data[[field]] <- values
  }
  data
}

check_species_totals <- function(data, fields) {
  if (!all(unlist(data[1L, fields], use.names = FALSE) == colSums(data[-1L, fields, drop = FALSE]))) {
    stop("TOTAL does not equal the sum of the two species in the aggregate export")
  }
}

# SQL uses SAFE_DIVIDE and rounds half away from zero to one decimal place.
check_reported_percent <- function(observed, exact, field) {
  expected <- sign(exact) * floor(abs(exact) * 10 + 0.5 + 1e-12) / 10
  if (!all(is.na(observed) == is.na(expected)) ||
      any(abs(observed - expected) > 1e-10, na.rm = TRUE)) {
    stop("Reported ", field, " disagrees with the exported counts")
  }
}

read_q10 <- function(results_dir) {
  counts <- c("n", "with_s", "duplicate_patients", "n_mono", "s_mono", "n_multiple", "s_multiple",
              "n_uncertain_specimens", "ref_n", "ref_s")
  data <- read_export(file.path(results_dir, "Q10_observed.csv"), "study_group", species,
                      counts, flags = "check_passed")
  check_species_totals(data, counts)
  with(data, stopifnot(
    "Q10 control failed" = all(tolower(check_passed) %in% "true"),
    "Q10 cohort check failed" = all(n == ref_n & with_s == ref_s & duplicate_patients == 0 & n_uncertain_specimens == 0),
    "Q10 specimen counts disagree" = all(n == n_mono + n_multiple & with_s == s_mono + s_multiple),
    "Q10 positives exceed group size" = all(s_mono <= n_mono & s_multiple <= n_multiple)
  ))
  data
}
