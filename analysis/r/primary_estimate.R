# Run with Rscript primary_estimate.R [output.pdf]. Requires base R and Cairo.
# Select a UTF-8 locale for punctuation in the Cairo labels.
if (!isTRUE(l10n_info()[["UTF-8"]])) {
  for (locale in c(".UTF-8", "C.UTF-8", "en_US.UTF-8")) {
    if (nzchar(suppressWarnings(Sys.setlocale("LC_CTYPE", locale))) &&
        isTRUE(l10n_info()[["UTF-8"]])) break
  }
}
args <- commandArgs(trailingOnly = TRUE)
if (length(args) > 1L) stop("Usage: Rscript primary_estimate.R [output.pdf]")
script_arg <- grep("^--file=", commandArgs(), value = TRUE)
script_dir <- if (length(script_arg)) dirname(sub("^--file=", "", script_arg[1L])) else "."
results_dir <- file.path(script_dir, "..", "..", "results")
output <- if (length(args)) args[1L] else file.path(results_dir, "primary_estimate.pdf")
source(file.path(script_dir, "observed_exports.R"))

category_fields <- c("c1_at_least_one_s", "c2_all_r", "c3_iv_with_i_conflict_or_missing_test",
                     "c4_no_iv_order_identified", "c5_uncertain_exposure")
pair_fields <- c("pairs_s", "pairs_i", "pairs_r", "conflicting_pairs",
                 "pairs_without_ast_code", "pairs_with_ast_code_but_no_test_at_index")
counts <- c("index_patients", "distinct_patients", category_fields, "patients_with_definite_iv",
            "patients_with_possible_iv_only", "patients_without_prescription_source", "patients_with_definite_and_additional_possible_agent",
            "patients_with_at_least_two_definite_agents", "definite_pairs", pair_fields, "pairs_with_overlapping_orders",
            "standard_iv_order_rows", "definite_order_rows_at_index", "definite_order_rows_with_ast_code",
            "n_interpretable", "interpretability_denominator", "category_balance_difference",
            "pair_balance_difference")
q06 <- read_export(file.path(results_dir, "Q06_observed.csv"), "study_group", species, counts,
                   "interpretability_pct", nullable = "interpretability_pct")
check_species_totals(q06, counts)
q10 <- read_q10(results_dir)
classes <- paste0("C", seq_len(5))
groups <- q06[c("study_group", "index_patients", category_fields, "patients_with_definite_iv")]
names(groups) <- c("group", "N", classes, "definite_IV")
groups$group[1L] <- "Total"
with(groups, stopifnot(
  "Q06 and Q10 primary cohort counts differ" = all(N == q10$n & C1 == q10$with_s),
  "Q06 requires a nonempty cohort in each species" = all(N > 0),
  "Q06 category counts disagree" = all(rowSums(groups[classes]) == N & q06$category_balance_difference == 0),
  "Q06 patient IDs are duplicated" = all(N == q06$distinct_patients),
  "Q06 definite IV counts disagree" = all(C1 + C2 + C3 <= definite_IV &
      N == definite_IV + C4 + q06$patients_with_possible_iv_only + q06$patients_without_prescription_source),
  "Q06 interpretable counts disagree" = all(q06$n_interpretable == C1 + C2 &
      q06$interpretability_denominator == N - C4),
  "Q06 pair counts disagree" = all(rowSums(q06[pair_fields]) == q06$definite_pairs &
      q06$pair_balance_difference == 0)
))
check_reported_percent(q06$interpretability_pct, 100 * q06$n_interpretable / q06$interpretability_denominator,
                       "Q06 interpretability_pct")

# Two-sided Wilson binomial intervals, without continuity correction.
estimate <- function(criterion, n, N) {
  stopifnot(all(n >= 0), all(n <= N))
  z <- stats::qnorm(.975)
  p <- n / N
  d <- 1 + z^2 / N
  centre <- (p + z^2 / (2 * N)) / d
  half <- z * sqrt(p * (1 - p) / N + z^2 / (4 * N^2)) / d
  data.frame(group = groups$group, criterion, n, N, pct = 100 * p,
             lower = 100 * pmax(0, centre - half), upper = 100 * pmin(1, centre + half))
}
primary <- estimate("Full cohort", groups$C1, groups$N)
treated <- estimate("Definite IV order", groups$C1, groups$definite_IV)
interpretable <- estimate("Interpretability", groups$C1 + groups$C2, groups$N - groups$C4)
print(groups, row.names = FALSE)
print(rbind(primary, treated, interpretable), digits = 6, row.names = FALSE)

if (!capabilities("cairo")) stop("Cairo graphics support is required.")
count <- function(r) sprintf("%d/%d", r$n, r$N)
pct_ci <- function(r) {
  if (r$N == 0) return("\u2014")
  number <- function(x) formatC(x, digits = 1L, format = "f", decimal.mark = ".")
  paste0(number(r$pct), "% (", number(r$lower), "\u2013", number(r$upper), ")")
}

draw_figure <- function(path) {
  grDevices::cairo_pdf(path, width = 8.5, height = 11, family = "Arial", bg = "white")
  on.exit(grDevices::dev.off(), add = TRUE)
  grid::grid.newpage()
  ink <- "#182F39"
  muted <- "#45616A"
  teal <- "#00766B"
  rule <- "#CCDBDD"
  label <- function(x, y, text, size = 11, color = ink, face = "plain", align = "left") {
    grid::grid.text(text, x = x, y = 1 - y, just = c(align, "centre"),
      gp = grid::gpar(fontfamily = "Arial", fontsize = size, fontface = face, col = color))
  }
  line <- function(x1, y1, x2, y2, color = rule, width = .7) {
    grid::grid.lines(c(x1, x2), 1 - c(y1, y2),
      gp = grid::gpar(col = color, lwd = width, lineend = "butt"))
  }
  left <- .064
  right <- .936
  label(left, .046, "MIMIC-IV v3.1   /   INTENSIVE CARE", 9, teal, "bold")
  label(left, .094, "IV prescriptions and in vitro susceptibility", 21, face = "bold")
  label(left, .132, sprintf("Adults in intensive care with an index E. coli or K. pneumoniae blood isolate (N = %d).", groups$N[1L]), 11.5)
  label(left, .161, "The index time was the earliest valid stored update across the isolate's direct susceptibility test records.", 10.3, muted)
  line(left, .186, right, .186)
  label(left, .218, "Primary result", 15, face = "bold")
  label(left, .244, "At least one active IV prescription for a drug with a direct susceptible (S) result by the index time.", 10.3)
  label(left, .280, "Group", 9.5, muted)
  label(.340, .280, "n/N", 9.5, muted, align = "right")
  label(right, .280, "Proportion (95% CI)", 9.5, muted, align = "right")
  ticks <- pretty(c(min(60, primary$lower), 100), n = 4)
  xs <- function(p) .405 + (p - min(ticks)) / diff(range(ticks)) * .274
  for (tick in ticks) {
    line(xs(tick), .300, xs(tick), .410, "#E2EAEA")
    label(xs(tick), .431, paste0(tick, "%"), 8.5, muted, align = "centre")
  }
  for (i in seq_len(nrow(primary))) {
    r <- primary[i, ]
    y <- .313 + (i-1) * .042
    color <- if (i == 1) teal else ink
    face <- if (i == 1) "bold" else "italic"
    label(left, y, r$group, 11, color, face)
    label(.340, y, count(r), 10.5, align = "right")
    line(xs(r$lower), y, xs(r$upper), y, color, 1.8)
    for (v in c(r$lower, r$upper)) line(xs(v), y-.005, xs(v), y+.005, color, 1.2)
    grid::grid.points(xs(r$pct), 1-y, pch = 16, default.units = "npc",
                      size = grid::unit(3, "mm"), gp = grid::gpar(col = color))
    label(right, y, pct_ci(r), 10.5, color, if (i == 1) "bold" else "plain", "right")
  }
  line(left, .455, right, .455)
  label(left, .489, "Prescriptions and interpretability", 15, face = "bold")
  label(left, .516, "Patient counts, proportions and two-sided 95% Wilson confidence intervals.", 10, muted)
  label(left, .552, "Group", 9.5, muted)
  label(.292, .552, "S among patients with a definite IV order*", 10, face = "bold")
  label(.647, .552, "Interpretable patients**", 10, face = "bold")
  line(left, .568, right, .568)
  for (i in seq_len(nrow(groups))) {
    y <- .588 + (i-1) * .032
    label(left, y, groups$group[i], 10.5, face = if (i == 1) "bold" else "italic")
    label(.292, y, paste(count(treated[i,]), pct_ci(treated[i,]), sep = "   "), 9.8)
    label(.647, y, paste(count(interpretable[i,]), pct_ci(interpretable[i,]), sep = "   "), 9.8)
  }
  label(left, .689, "* Among patients with a definite IV order, the numerator counts those with a direct S result for an ordered drug.", 9.5, muted)
  label(left, .711, "** (C1 + C2) / (N \u2212 C4). Patients with uncertain exposure (C5) remain in the denominator.", 9.5, muted)
  line(left, .735, right, .735)
  label(left, .769, "Patient classification at the index time", 15, face = "bold")
  positions <- c(left, .42, .55, .68, .81, right)
  label(left, .800, "Group", 9.5, muted)
  for (j in seq_along(classes)) label(positions[j+1], .800, classes[j], 9.5, muted, "bold", "right")
  line(left, .813, right, .813)
  for (i in seq_len(nrow(groups))) {
    y <- .830 + (i-1) * .025
    label(left, y, groups$group[i], 10, face = if (i == 1) "bold" else "italic")
    for (j in seq_along(classes)) label(positions[j+1], y, groups[[classes[j]]][i], 10, align = "right")
  }
  label(left, .913, "C1  At least one definite IV drug with S.    C2  All definite and possible drugs R.    C3  I, missing or conflicting result.", 9.4)
  label(left, .939, "C4  No active IV order identified in the available prescription records.    C5  Uncertain exposure.", 9.4)
  line(left, .956, right, .956)
  label(left, .977, "IV = intravenous. CI = confidence interval. S = susceptible. I = intermediate. R = resistant.", 8.5, muted)
}
draw_figure(output)
