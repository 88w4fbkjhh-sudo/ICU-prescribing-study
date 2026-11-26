# Run with Rscript robustness.R [output.pdf]. Uses only base R and grid.
args <- commandArgs(trailingOnly = TRUE)
if (length(args) > 1L) stop("Usage: Rscript robustness.R [output.pdf]")
script_arg <- grep("^--file=", commandArgs(), value = TRUE)
script_dir <- if (length(script_arg)) dirname(sub("^--file=", "", script_arg[1L])) else "."
results_dir <- file.path(script_dir, "..", "..", "results")
output <- if (length(args)) args[1L] else file.path(results_dir, "sensitivity_analyses.pdf")
source(file.path(script_dir, "observed_exports.R"))

analyses <- c("primary_lower_bound", "monomicrobial_specimens_only",
              "prescription_source_without_additional_possible_agents",
              "definite_iv_without_additional_possible_agents",
              "possible_orders_with_direct_s", "extreme_scenario_all_c3_and_c5_positive")
exclusions <- c("excluded_specimens_with_multiple_organism_codes", "excluded_specimens_with_uncertain_composition")
percents <- c("percent", "difference_vs_primary_pp")
q09 <- read_export(file.path(results_dir, "Q09_observed.csv"), "analysis", analyses,
                   c("with_s", "denominator", exclusions), percents, nullable = c(exclusions, percents))
q10 <- read_q10(results_dir)
with(q09, stopifnot(
  "Q09 positives exceed cohort size" = all(with_s <= denominator) && denominator[1L] > 0,
  "Q09 and Q10 primary counts differ" = denominator[1L] == q10$n[1L] && with_s[1L] == q10$with_s[1L],
  "Q09 and Q10 monomicrobial counts differ" = denominator[2L] == q10$n_mono[1L] && with_s[2L] == q10$s_mono[1L],
  "Q09 and Q10 specimen exclusions differ" = excluded_specimens_with_multiple_organism_codes[2L] == q10$n_multiple[1L] &&
      excluded_specimens_with_uncertain_composition[2L] == q10$n_uncertain_specimens[1L],
  "Q09 exclusions belong only to the monomicrobial analysis" = all(is.na(q09[-2L, exclusions])),
  "Q09 restricted cohorts are inconsistent" = denominator[4L] <= denominator[3L] && denominator[3L] <= denominator[1L] &&
      with_s[4L] == with_s[3L] && with_s[3L] <= with_s[1L],
  "Q09 hypothetical scenarios are inconsistent" = all(denominator[5:6] == denominator[1L]) &&
      with_s[1L] <= with_s[5L] && with_s[5L] <= with_s[6L]
))
results <- data.frame(
  label = c("All index patients", "Monomicrobial index specimen",
            "Prescription source, no additional possible drug",
            "Same restriction, with at least one definite IV drug",
            "Count possible orders with documented S as active",
            "Count all C3 and C5 patients as positive"),
  positive = q09$with_s, patients = q09$denominator,
  reported_pct = q09$percent, reported_diff_pp = q09$difference_vs_primary_pp,
  hypothetical = c(FALSE, FALSE, FALSE, FALSE, TRUE, TRUE)
)
results$pct <- 100 * results$positive / results$patients
check_reported_percent(results$reported_pct, results$pct, "Q09 percent")
check_reported_percent(results$reported_diff_pp, results$pct - results$pct[1L], "Q09 difference_vs_primary_pp")

draw_figure <- function(path, data) {
  grDevices::cairo_pdf(path, width = 11, height = 6.7, family = "Arial", bg = "white")
  on.exit(grDevices::dev.off(), add = TRUE)
  grid::grid.newpage()
  ink <- "#182F39"
  muted <- "#45616A"
  teal <- "#00766B"
  ochre <- "#94601C"
  rule <- "#CCDBDD"
  label <- function(x, y, text, size = 11, color = ink, face = "plain", align = "left") {
    grid::grid.text(text, x = x, y = 1 - y, just = c(align, "centre"),
      gp = grid::gpar(fontfamily = "Arial", fontsize = size, fontface = face, col = color))
  }
  line <- function(x1, y1, x2, y2, color = rule, width = 0.8, type = "solid") {
    grid::grid.lines(c(x1, x2), 1 - c(y1, y2),
      gp = grid::gpar(col = color, lwd = width, lty = type, lineend = "butt"))
  }
  ticks <- pretty(c(min(80, data$pct, na.rm = TRUE), 100), n = 4)
  chart_x <- function(value) .554 + (value - min(ticks)) / diff(range(ticks)) * .192
  left <- .048
  right <- .951
  label(left, .058, "MIMIC-IV v3.1   /   INTENSIVE CARE", 9, teal, "bold")
  label(left, .13, "Sensitivity of the primary estimate", 24, face = "bold")
  label(left, .20, "At least one active IV prescription for a drug with a direct susceptible (S) result for the index isolate by the index time.", 11, muted)
  line(left, .248, right, .248)
  label(left, .289, "Analysis", 10, muted, "bold")
  label(.493, .289, "n/N", 10, muted, "bold", "right")
  label(.837, .289, "Percent", 10, muted, "bold", "right")
  label(right, .289, "Change (pp)", 10, muted, "bold", "right")
  for (tick in ticks) {
    label(chart_x(tick), .289, paste0(tick, "%"), 8, muted, align = "centre")
    line(chart_x(tick), .320, chart_x(tick), .788, "#E7EDEE", .6)
  }
  line(chart_x(data$pct[1L]), .319, chart_x(data$pct[1L]), .794, teal, 1, "dashed")
  label(left, .348, "Observed results", 12, teal, "bold")
  label(left, .645, "Hypothetical scenarios", 12, ochre, "bold")
  row_y <- c(.399, .461, .523, .585, .695, .757)
  for (i in seq_len(nrow(data))) {
    y <- row_y[i]
    color <- if (data$hypothetical[i]) ochre else teal
    face <- if (i == 1L) "bold" else "plain"
    label(left, y, data$label[i], 10.7, face = face)
    label(.493, y, sprintf("%d/%d", data$positive[i], data$patients[i]), 11, face = face, align = "right")
    percent <- delta <- "\u2014"
    if (data$patients[i] > 0) {
      grid::grid.points(chart_x(data$pct[i]), 1 - y, default.units = "npc",
        pch = if (data$hypothetical[i]) 1 else 16, size = grid::unit(3.3, "mm"),
        gp = grid::gpar(col = color, lwd = 1.7))
      percent <- sprintf("%.1f%%", data$reported_pct[i])
      delta <- if (i == 1L) "0.0" else sprintf("%+.1f", data$reported_diff_pp[i])
    }
    label(.837, y, percent, 11, face = face, align = "right")
    label(right, y, delta, 11, face = face, align = "right")
  }
  line(left, .813, right, .813)
  label(left, .859, "The dashed line marks the primary estimate. Differences in percentage points (pp) use the unrounded proportions.", 9.5, muted)
  label(left, .903, sprintf("Both hypothetical scenarios include all %d patients. C3 includes a definite IV order with an intermediate, missing or conflicting result.", data$patients[1L]), 9.5, muted)
  label(left, .942, "C5 denotes uncertain prescription exposure.", 9.5, muted)
}
draw_figure(output, results)
