#!/usr/bin/env Rscript
# Cross-species MAXNET summary for the spatial CV page.
# Influence: spatial CV MAXNET permutation importance.
# Response: saved combined-Med MAXNET models, predicted across each variable
# while the other variables stay at the study-range median.
# Usage: Rscript R/compute_maxnet_cross_species_summary.R

source("R/config.R")
setwd(PROJECT_ROOT)

suppressPackageStartupMessages({
  library(biomod2)
  library(terra)
})

reports_dir <- file.path(PROJECT_ROOT, "outputs/reports")
vars <- c("thetao", "tob", "nppv", "mlotst", "o2", "gebco_bathy", "gebco_slope")

vi <- utils::read.csv(file.path(reports_dir, "spatial_cv_variable_importance.csv"), stringsAsFactors = FALSE)
vi <- vi[
  vi$model == "MAXNET" &
    vi$importance_metric == "biomod2_var_imp" &
    vi$fold == "mean_across_folds" &
    vi$variable %in% vars,
  ,
  drop = FALSE
]
vi$value <- suppressWarnings(as.numeric(vi$value))
vi <- vi[!is.na(vi$value), , drop = FALSE]

sp_vi <- stats::aggregate(value ~ species + variable, data = vi, FUN = mean)
influence <- do.call(rbind, lapply(vars, function(v) {
  x <- sp_vi$value[sp_vi$variable == v]
  data.frame(
    variable = v,
    n_species = length(x),
    mean_importance = mean(x),
    median_importance = stats::median(x),
    stringsAsFactors = FALSE
  )
}))

top_var <- do.call(rbind, lapply(split(sp_vi, sp_vi$species), function(d) {
  d <- d[order(-d$value, d$variable), , drop = FALSE]
  data.frame(species = d$species[1], top_variable = d$variable[1], top_value = d$value[1], stringsAsFactors = FALSE)
}))
top_counts <- as.data.frame(table(top_var$top_variable), stringsAsFactors = FALSE)
names(top_counts) <- c("variable", "n_top")
influence <- merge(influence, top_counts, by = "variable", all.x = TRUE)
influence$n_top[is.na(influence$n_top)] <- 0L
influence$top_share <- influence$n_top / nrow(top_var)
influence <- influence[order(-influence$mean_importance, influence$variable), ]

env <- terra::rast(file.path(PROJECT_ROOT, "data/env/sdm_env_stack.tif"))
env <- terra::crop(env, terra::ext(STUDY_BBOX$xmin, STUDY_BBOX$xmax, STUDY_BBOX$ymin, STUDY_BBOX$ymax))
set.seed(42)
samp <- terra::spatSample(env, size = 2000, method = "random", df = TRUE, na.rm = TRUE)
base <- samp[1, vars, drop = FALSE]
for (v in vars) base[[v]] <- stats::median(samp[[v]], na.rm = TRUE)
grids <- lapply(vars, function(v) {
  seq(stats::quantile(samp[[v]], 0.02, na.rm = TRUE), stats::quantile(samp[[v]], 0.98, na.rm = TRUE), length.out = 30)
})
names(grids) <- vars

load_maxnet <- function(path) {
  e <- new.env(parent = emptyenv())
  load(path, envir = e)
  obj <- e[[basename(path)]]
  if (is.null(obj)) obj <- e[[ls(e)[1]]]
  biomod2::get_formal_model(obj)
}

predict_maxnet <- function(fit, newdata) {
  as.numeric(stats::predict(fit, newdata = newdata, clamp = TRUE, type = "logistic"))
}

classify_response <- function(y) {
  n <- length(y)
  if (n < 5L || all(is.na(y))) return("unavailable")
  rng <- max(y, na.rm = TRUE) - min(y, na.rm = TRUE)
  if (!is.finite(rng) || rng < 0.02) return("flat")
  i_max <- which.max(y)
  i_min <- which.min(y)
  low <- mean(y[1:3])
  high <- mean(y[(n - 2):n])
  mid_lo <- floor(n / 3)
  mid_hi <- ceiling(2 * n / 3)
  if (i_max > mid_lo && i_max < mid_hi && low < y[i_max] - 0.02 && high < y[i_max] - 0.02) {
    return("peaks in the middle")
  }
  if (i_min > mid_lo && i_min < mid_hi && low > y[i_min] + 0.02 && high > y[i_min] + 0.02) {
    return("lowest in the middle")
  }
  if (high > low + 0.02) return("rises")
  if (low > high + 0.02) return("falls")
  "mixed"
}

fit_summary <- utils::read.csv(file.path(reports_dir, "combined_med_fit_summary.csv"), stringsAsFactors = FALSE)
species_ok <- fit_summary$species[fit_summary$status == "ok"]

response_rows <- list()
curve_rows <- list()
failed <- character()
for (i in seq_along(species_ok)) {
  species <- species_ok[[i]]
  sid <- gsub(" ", ".", species)
  model_dir <- file.path(PROJECT_ROOT, OUT_MODELS, sid, "combined_med_final", sid, "models", "combined_med_final")
  files <- list.files(model_dir, pattern = "_MAXNET$", full.names = TRUE)
  if (!length(files)) {
    scv_root <- file.path(PROJECT_ROOT, OUT_MODELS, sid)
    files <- list.files(scv_root, pattern = "_MAXNET$", recursive = TRUE, full.names = TRUE)
    files <- files[grepl("spatial_cv_", files, fixed = TRUE)]
  }
  if (!length(files)) {
    failed <- c(failed, species)
    next
  }
  fits <- lapply(files, function(p) tryCatch(load_maxnet(p), error = function(e) NULL))
  fits <- Filter(Negate(is.null), fits)
  if (!length(fits)) {
    failed <- c(failed, species)
    next
  }
  for (v in vars) {
    xs <- grids[[v]]
    nd <- base[rep(1, length(xs)), vars, drop = FALSE]
    nd[[v]] <- xs
    preds <- vapply(fits, function(fit) {
      tryCatch(predict_maxnet(fit, nd), error = function(e) rep(NA_real_, length(xs)))
    }, numeric(length(xs)))
    y <- if (is.null(dim(preds))) preds else rowMeans(preds, na.rm = TRUE)
    response_rows[[length(response_rows) + 1L]] <- data.frame(
      species = species,
      variable = v,
      response = classify_response(y),
      suitability_low = mean(y[1:3]),
      suitability_high = mean(y[(length(y) - 2):length(y)]),
      stringsAsFactors = FALSE
    )
    curve_rows[[length(curve_rows) + 1L]] <- data.frame(
      species = species,
      variable = v,
      step = seq_along(xs),
      value = xs,
      suitability = y,
      stringsAsFactors = FALSE
    )
  }
  if (i %% 25L == 0L || i == length(species_ok)) {
    message(format(Sys.time(), "%H:%M:%S"), " RESPONSE ", i, "/", length(species_ok), " ", species)
  }
}

response <- if (length(response_rows)) do.call(rbind, response_rows) else data.frame()
curves <- if (length(curve_rows)) do.call(rbind, curve_rows) else data.frame()

action <- do.call(rbind, lapply(vars, function(v) {
  d <- response[response$variable == v, , drop = FALSE]
  tab <- table(factor(d$response, levels = c("rises", "falls", "peaks in the middle", "lowest in the middle", "flat", "mixed", "unavailable")))
  top_name <- names(tab)[which.max(tab)]
  data.frame(
    variable = v,
    n_species = nrow(d),
    main_response = top_name,
    n_main = as.integer(tab[[top_name]]),
    main_share = as.integer(tab[[top_name]]) / nrow(d),
    n_rises = as.integer(tab[["rises"]]),
    n_falls = as.integer(tab[["falls"]]),
    n_peaks = as.integer(tab[["peaks in the middle"]]),
    n_troughs = as.integer(tab[["lowest in the middle"]]),
    n_flat = as.integer(tab[["flat"]]),
    n_mixed = as.integer(tab[["mixed"]]),
    stringsAsFactors = FALSE
  )
}))

mean_curve <- stats::aggregate(suitability ~ variable + step, data = curves, FUN = mean)
mean_value <- stats::aggregate(value ~ variable + step, data = curves, FUN = mean)
mean_curve <- merge(mean_curve, mean_value, by = c("variable", "step"))

cor_df <- utils::read.csv(file.path(reports_dir, "env_predictor_correlation.csv"), stringsAsFactors = FALSE, check.names = FALSE)
names(cor_df)[1] <- "variable"

utils::write.csv(influence, file.path(reports_dir, "maxnet_cross_species_influence.csv"), row.names = FALSE)
utils::write.csv(action, file.path(reports_dir, "maxnet_cross_species_response.csv"), row.names = FALSE)
utils::write.csv(response, file.path(reports_dir, "maxnet_species_response.csv"), row.names = FALSE)
utils::write.csv(mean_curve, file.path(reports_dir, "maxnet_mean_response_curve.csv"), row.names = FALSE)
utils::write.csv(top_var, file.path(reports_dir, "maxnet_species_top_variable.csv"), row.names = FALSE)

meta <- data.frame(
  item = c(
    "influence_n_species",
    "response_n_species",
    "response_failed_n",
    "correlation_source"
  ),
  value = c(
    length(unique(sp_vi$species)),
    length(unique(response$species)),
    length(failed),
    "outputs/reports/env_predictor_correlation.csv"
  ),
  stringsAsFactors = FALSE
)
utils::write.csv(meta, file.path(reports_dir, "maxnet_cross_species_meta.csv"), row.names = FALSE)

cat("MAXNET CROSS-SPECIES SUMMARY\n")
cat("influence species:", length(unique(sp_vi$species)), "\n")
print(influence, row.names = FALSE)
cat("response species:", length(unique(response$species)), " failed:", length(failed), "\n")
print(action, row.names = FALSE)
if (length(failed)) cat("failed:", paste(failed, collapse = "; "), "\n")
cat("Wrote maxnet cross-species summary tables\n")
