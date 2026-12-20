#!/usr/bin/env Rscript
# Merge KUMO per-fold CSV rows into spatial_cv_*_*_per_fold.csv; winners + model_comparison refresh.

source("R/config.R")
setwd(PROJECT_ROOT)
source("R/00_packages.R")
source("R/biomod2_v4_helpers_spatial.R")
source("R/export_spatial_cv_tabular_for_kumo.R")
suppressPackageStartupMessages(library(dplyr))

reports_dir <- file.path(PROJECT_ROOT, "outputs/reports")

merge_one_kumo_per_fold <- function(source, sp_slug) {
  base <- file.path(reports_dir, paste0("spatial_cv_", source, "_", sp_slug, "_per_fold.csv"))
  kumo <- file.path(reports_dir, paste0("spatial_cv_", source, "_", sp_slug, "_kumo_per_fold.csv"))
  if (!file.exists(base) || !file.exists(kumo)) {
    return(invisible(FALSE))
  }
  d0 <- utils::read.csv(base, stringsAsFactors = FALSE)
  d0 <- d0[d0$algo != "KUMO", , drop = FALSE]
  dk <- utils::read.csv(kumo, stringsAsFactors = FALSE)
  dk$algo <- "KUMO"
  utils::write.csv(rbind(d0, dk), base, row.names = FALSE)
  TRUE
}

combos <- spatial_cv_kumo_list_combos(reports_dir)
merged <- 0L
for (cmb in combos) {
  if (isTRUE(merge_one_kumo_per_fold(cmb$source, cmb$sp_slug))) {
    merged <- merged + 1L
  }
}
message("Merged KUMO rows into ", merged, " per-fold report(s)")

sources <- c(
  "gbif", "medits", "obis",
  "israel_trawl_day", "israel_trawl_night"
)
for (src in sources) {
  spatial_cv_merge_species_reports(src, reports_dir = reports_dir)
}

primary_metric_for <- function(source) {
  if (identical(source, "gbif")) "BOYCE" else "TSS"
}

winner_rows <- list()
for (cmb in combos) {
  base <- file.path(
    reports_dir,
    paste0("spatial_cv_", cmb$source, "_", cmb$sp_slug, "_per_fold.csv")
  )
  if (!file.exists(base)) next
  d <- utils::read.csv(base, stringsAsFactors = FALSE)
  d$validation <- suppressWarnings(as.numeric(d$validation))
  d <- d[!is.na(d$validation), ]
  pri <- primary_metric_for(cmb$source)
  kumo_pri <- d[d$algo == "KUMO" & d$metric.eval == pri, "validation", drop = TRUE]
  if (!length(kumo_pri) || all(is.na(kumo_pri))) next
  kumo_mean <- mean(kumo_pri, na.rm = TRUE)
  others <- d[d$algo != "KUMO" & d$metric.eval == pri, , drop = FALSE]
  if (!nrow(others)) next
  best_other <- others %>%
    dplyr::group_by(.data$algo) %>%
    dplyr::summarise(m = mean(.data$validation, na.rm = TRUE), .groups = "drop") %>%
    dplyr::arrange(dplyr::desc(.data$m))
  best_algo <- best_other$algo[1]
  best_mean <- best_other$m[1]
  kumo_wins <- is.finite(kumo_mean) && kumo_mean > best_mean + 1e-9
  winner_rows[[length(winner_rows) + 1]] <- data.frame(
    source = cmb$source,
    species = cmb$species,
    sp_slug = cmb$sp_slug,
    primary_metric = pri,
    winner_algo = if (kumo_wins) "KUMO" else best_algo,
    kumo_mean_primary = round(kumo_mean, 4),
    best_other_algo = best_algo,
    best_other_mean = round(best_mean, 4),
    used_kumo_for_map = if (kumo_wins) "yes" else "no",
    stringsAsFactors = FALSE
  )
}

win_path <- file.path(reports_dir, "kumo_spatial_cv_winner_summary.csv")
wdf <- NULL
if (length(winner_rows)) {
  wdf <- dplyr::bind_rows(winner_rows)
  utils::write.csv(wdf, win_path, row.names = FALSE)
  message(
    "Wrote ", win_path, " — Kumo wins: ",
    sum(wdf$used_kumo_for_map == "yes"), " / ", nrow(wdf)
  )
} else {
  message("No KUMO metrics found for winner summary")
}

plot_kumo_winner_maps <- function(win_df, reports_dir) {
  media_dir <- file.path(reports_dir, "media")
  dir.create(media_dir, recursive = TRUE, showWarnings = FALSE)
  maps_root <- file.path(PROJECT_ROOT, "outputs/maps")
  win_df <- win_df[win_df$used_kumo_for_map == "yes", , drop = FALSE]
  if (!nrow(win_df)) {
    return(invisible(0L))
  }
  n <- 0L
  for (i in seq_len(nrow(win_df))) {
    src <- win_df$source[i]
    slug <- win_df$sp_slug[i]
    pts_csv <- file.path(maps_root, src, slug, "kumo_suitability_points.csv")
    if (!file.exists(pts_csv)) next
    pts <- utils::read.csv(pts_csv, stringsAsFactors = FALSE)
    if (!all(c("x", "y", "suitability") %in% names(pts))) next
    out_png <- file.path(media_dir, paste0("spatial_cv_", src, "_", slug, "_kumo_suitability.png"))
    grDevices::png(out_png, width = 900, height = 700, res = 120)
    cols <- grDevices::colorRampPalette(c("#2166ac", "#ffffbf", "#b2182b"))(64)
    graphics::plot(
      pts$x, pts$y, col = cols[1 + floor(63 * pts$suitability)], pch = 15, cex = 0.35,
      xlab = "Longitude", ylab = "Latitude",
      main = paste0(win_df$species[i], " — Kumo suitability (", src, ")")
    )
    grDevices::dev.off()
    n <- n + 1L
  }
  invisible(n)
}

if (!is.null(wdf) && nrow(wdf)) {
  n_maps <- plot_kumo_winner_maps(wdf, reports_dir)
  message("Plotted ", n_maps, " Kumo suitability map(s)")
}

message("Re-run: Rscript outputs/reports/_build_summary_html.R")