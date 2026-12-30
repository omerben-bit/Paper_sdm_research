#!/usr/bin/env Rscript
# Cross-species summary from the 352-species SDM outputs.
# Usage: Rscript R/compute_cross_species_summary.R

source("R/config.R")
setwd(PROJECT_ROOT)

reports_dir <- file.path(PROJECT_ROOT, "outputs/reports")

species_score <- function(source, metric) {
  files <- list.files(
    reports_dir,
    pattern = paste0("^spatial_cv_", source, "_.*_per_fold\\.csv$"),
    full.names = TRUE
  )
  rows <- lapply(files, function(path) {
    d <- utils::read.csv(path, stringsAsFactors = FALSE)
    d$validation <- suppressWarnings(as.numeric(d$validation))
    d <- d[d$metric.eval == metric & !is.na(d$validation), , drop = FALSE]
    if (!nrow(d)) {
      return(NULL)
    }
    data.frame(
      species = d$species[1],
      score = mean(d$validation),
      n_fold_scores = nrow(d),
      stringsAsFactors = FALSE
    )
  })
  rows <- Filter(Negate(is.null), rows)
  if (!length(rows)) {
    return(data.frame(species = character(), score = numeric(), n_fold_scores = integer()))
  }
  do.call(rbind, rows)
}

summarise_scores <- function(df, label) {
  list(
    metric = label,
    n_species = nrow(df),
    mean = if (nrow(df)) mean(df$score) else NA_real_,
    median = if (nrow(df)) stats::median(df$score) else NA_real_
  )
}

medits <- species_score("medits", "TSS")
gbif <- species_score("gbif", "BOYCE")

vi_path <- file.path(reports_dir, "combined_med_variable_importance.csv")
vi <- utils::read.csv(vi_path, stringsAsFactors = FALSE)
vi$value <- suppressWarnings(as.numeric(vi$value))
vi <- vi[!is.na(vi$value), , drop = FALSE]
vi_mean <- stats::aggregate(value ~ species + variable, data = vi, FUN = mean)

temp_species <- unique(vi_mean$species)
thetao <- vi_mean$value[vi_mean$variable == "thetao"]
tob <- vi_mean$value[vi_mean$variable == "tob"]
# Align temperature vectors to species that have that variable.
thetao_df <- vi_mean[vi_mean$variable == "thetao", , drop = FALSE]
tob_df <- vi_mean[vi_mean$variable == "tob", , drop = FALSE]

top_var <- do.call(rbind, lapply(split(vi_mean, vi_mean$species), function(d) {
  d <- d[order(-d$value, d$variable), , drop = FALSE]
  data.frame(
    species = d$species[1],
    top_variable = d$variable[1],
    top_value = d$value[1],
    temperature_top = d$variable[1] %in% c("thetao", "tob"),
    stringsAsFactors = FALSE
  )
}))

range_path <- file.path(reports_dir, "biooracle_2100_suitable_area_change.csv")
range_df <- if (file.exists(range_path)) {
  utils::read.csv(range_path, stringsAsFactors = FALSE)
} else {
  data.frame()
}

range_summary <- function(df, slug) {
  if (!nrow(df) || !"scenario_slug" %in% names(df)) {
    return(list(
      scenario = slug, n_species = 0L, mean_pct = NA_real_, median_pct = NA_real_,
      n_lose = 0L, n_gain = 0L, n_unchanged = 0L
    ))
  }
  d <- df[df$scenario_slug == slug & !is.na(df$pct_change_suitable_area), , drop = FALSE]
  list(
    scenario = slug,
    n_species = nrow(d),
    mean_pct = if (nrow(d)) mean(d$pct_change_suitable_area) else NA_real_,
    median_pct = if (nrow(d)) stats::median(d$pct_change_suitable_area) else NA_real_,
    n_lose = sum(d$direction == "lose"),
    n_gain = sum(d$direction == "gain"),
    n_unchanged = sum(d$direction == "unchanged")
  )
}

medits_s <- summarise_scores(medits, "MEDITS TSS")
gbif_s <- summarise_scores(gbif, "GBIF Boyce")
rcp26 <- range_summary(range_df, "optimistic")
rcp45 <- range_summary(range_df, "central")
rcp85 <- range_summary(range_df, "pessimistic")

out <- data.frame(
  item = c(
    "medits_tss_n_species", "medits_tss_mean", "medits_tss_median",
    "gbif_boyce_n_species", "gbif_boyce_mean", "gbif_boyce_median",
    "temp_n_species",
    "thetao_importance_mean", "thetao_importance_median",
    "tob_importance_mean", "tob_importance_median",
    "temperature_top_n", "temperature_top_share",
    "rcp26_n_species", "rcp26_mean_pct", "rcp26_median_pct", "rcp26_n_lose", "rcp26_n_gain", "rcp26_n_unchanged",
    "rcp45_n_species", "rcp45_mean_pct", "rcp45_median_pct", "rcp45_n_lose", "rcp45_n_gain", "rcp45_n_unchanged",
    "rcp85_n_species", "rcp85_mean_pct", "rcp85_median_pct", "rcp85_n_lose", "rcp85_n_gain", "rcp85_n_unchanged"
  ),
  value = c(
    medits_s$n_species, medits_s$mean, medits_s$median,
    gbif_s$n_species, gbif_s$mean, gbif_s$median,
    length(temp_species),
    mean(thetao_df$value), stats::median(thetao_df$value),
    mean(tob_df$value), stats::median(tob_df$value),
    sum(top_var$temperature_top), mean(top_var$temperature_top),
    rcp26$n_species, rcp26$mean_pct, rcp26$median_pct, rcp26$n_lose, rcp26$n_gain, rcp26$n_unchanged,
    rcp45$n_species, rcp45$mean_pct, rcp45$median_pct, rcp45$n_lose, rcp45$n_gain, rcp45$n_unchanged,
    rcp85$n_species, rcp85$mean_pct, rcp85$median_pct, rcp85$n_lose, rcp85$n_gain, rcp85$n_unchanged
  ),
  stringsAsFactors = FALSE
)
gainloss_path <- file.path(reports_dir, "biooracle_2100_range_gain_loss_centroid_summary.csv")
if (file.exists(gainloss_path)) {
  gl <- utils::read.csv(gainloss_path, stringsAsFactors = FALSE)
  slug_of <- c(optimistic = "rcp26", central = "rcp45", pessimistic = "rcp85")
  extra_item <- character()
  extra_value <- numeric()
  for (i in seq_len(nrow(gl))) {
    slug <- unname(slug_of[[gl$scenario_slug[i]]])
    extra_item <- c(
      extra_item,
      paste0(slug, c(
        "_n_gainloss_species", "_n_shift", "_n_shift_blank",
        "_mean_gain_cells", "_median_gain_cells",
        "_mean_loss_cells", "_median_loss_cells",
        "_mean_stable_cells", "_median_stable_cells",
        "_mean_pct_gain", "_median_pct_gain",
        "_mean_pct_loss", "_median_pct_loss",
        "_mean_centroid_shift_km", "_median_centroid_shift_km",
        "_mean_latitude_shift_km", "_median_latitude_shift_km"
      ))
    )
    extra_value <- c(
      extra_value,
      gl$n_species[i], gl$n_shift[i], gl$n_shift_blank[i],
      gl$mean_gain_cells[i], gl$median_gain_cells[i],
      gl$mean_loss_cells[i], gl$median_loss_cells[i],
      gl$mean_stable_cells[i], gl$median_stable_cells[i],
      gl$mean_pct_gain[i], gl$median_pct_gain[i],
      gl$mean_pct_loss[i], gl$median_pct_loss[i],
      gl$mean_centroid_shift_km[i], gl$median_centroid_shift_km[i],
      gl$mean_latitude_shift_km[i], gl$median_latitude_shift_km[i]
    )
  }
  out <- rbind(out, data.frame(item = extra_item, value = extra_value, stringsAsFactors = FALSE))
}
utils::write.csv(out, file.path(reports_dir, "cross_species_summary.csv"), row.names = FALSE)
utils::write.csv(medits, file.path(reports_dir, "cross_species_medits_tss.csv"), row.names = FALSE)
utils::write.csv(gbif, file.path(reports_dir, "cross_species_gbif_boyce.csv"), row.names = FALSE)
utils::write.csv(top_var, file.path(reports_dir, "cross_species_temperature_top.csv"), row.names = FALSE)

fmt <- function(x, digits = 3) {
  if (length(x) == 0 || is.na(x)) "NA" else format(round(as.numeric(x), digits), nsmall = digits, trim = TRUE)
}
cat("CROSS-SPECIES SUMMARY\n")
cat("study_species:", length(DATASET_SPECIES), "\n")
cat("MEDITS TSS n_species:", medits_s$n_species, " mean:", fmt(medits_s$mean), " median:", fmt(medits_s$median), "\n")
cat("GBIF Boyce n_species:", gbif_s$n_species, " mean:", fmt(gbif_s$mean), " median:", fmt(gbif_s$median), "\n")
cat("Temperature importance n_species:", length(temp_species), "\n")
cat("thetao mean:", fmt(mean(thetao_df$value)), " median:", fmt(stats::median(thetao_df$value)), "\n")
cat("tob mean:", fmt(mean(tob_df$value)), " median:", fmt(stats::median(tob_df$value)), "\n")
cat(
  "temperature top predictor:", sum(top_var$temperature_top), "/", nrow(top_var),
  " share:", fmt(mean(top_var$temperature_top)), "\n"
)
for (rs in list(rcp26, rcp45, rcp85)) {
  cat(
    rs$scenario, " n_species:", rs$n_species,
    " mean_pct:", fmt(rs$mean_pct, 2),
    " median_pct:", fmt(rs$median_pct, 2),
    " lose:", rs$n_lose, " gain:", rs$n_gain, " unchanged:", rs$n_unchanged, "\n"
  )
}
cat("oxygen_and_production: held at present CMEMS values; only thetao and tob change in the 2100 stacks\n")
cat("Wrote outputs/reports/cross_species_summary.csv\n")
