#!/usr/bin/env Rscript
# Gain, loss, stable cells and binary suitable-cell centroid shift, present vs 2100.
# Uses the same ensemble maps, saved TSS/Boyce cutoffs, and species as
# R/compute_2100_range_change.R. Does not refit models.
# Usage: Rscript R/compute_2100_range_gain_loss_centroid.R

source("R/config.R")
setwd(PROJECT_ROOT)
source("R/00_packages.R")
source("R/biomod2_v4_helpers.R")
source("R/combined_med_future_projection.R")

suppressPackageStartupMessages({
  library(terra)
})

reports_dir <- file.path(PROJECT_ROOT, "outputs/reports")
maps_root <- file.path(PROJECT_ROOT, OUT_MAPS)

change_path <- file.path(reports_dir, "biooracle_2100_suitable_area_change.csv")
cutoff_path <- file.path(reports_dir, "combined_med_ensemble_tss_cutoff.csv")
if (!file.exists(change_path) || !file.exists(cutoff_path)) {
  stop("Missing saved range-change or cutoff table", call. = FALSE)
}

change_df <- utils::read.csv(change_path, stringsAsFactors = FALSE)
cutoff_df <- utils::read.csv(cutoff_path, stringsAsFactors = FALSE)

scenarios <- list(
  optimistic = list(slug = "optimistic", folder = "rcp26", rcp = "RCP26", label = "Optimistic — RCP2.6"),
  central = list(slug = "central", folder = "rcp45", rcp = "RCP45", label = "Central — RCP4.5 (~SSP2-4.5)"),
  pessimistic = list(slug = "pessimistic", folder = "rcp85", rcp = "RCP85", label = "Pessimistic — RCP8.5")
)

cutoff_from_eval <- function(ev, metric) {
  if (is.null(ev) || !nrow(ev) || !"metric.eval" %in% names(ev)) {
    return(NA_real_)
  }
  hit <- ev$metric.eval == metric & !is.na(ev$cutoff)
  if (!any(hit)) {
    return(NA_real_)
  }
  mean(as.numeric(ev$cutoff[hit]))
}

ensemble_suitability_cutoff <- function(species) {
  sp_name <- gsub(" ", ".", species)
  model_dir <- file.path(PROJECT_ROOT, OUT_MODELS, sp_name, "combined_med_final")
  with_biomod_workdir(model_dir, {
    ev <- NULL
    ens_path <- file.path(sp_name, paste0(sp_name, ".combined_med_final.ensemble.models.out"))
    if (file.exists(ens_path)) {
      bm.em <- combined_med_load_biomod_out(model_dir, sp_name, "combined_med_final", "ensemble.models")
      ev <- as.data.frame(biomod2::get_evaluations(bm.em))
    }
    if (is.null(ev) || !nrow(ev)) {
      bm.mod <- combined_med_load_biomod_out(model_dir, sp_name, "combined_med_final", "models")
      ev <- as.data.frame(biomod2::get_evaluations(bm.mod))
    }
    tss <- cutoff_from_eval(ev, "TSS")
    if (!is.na(tss)) {
      return(list(cutoff = tss, metric = "TSS"))
    }
    boyce <- cutoff_from_eval(ev, "BOYCE")
    if (!is.na(boyce)) {
      return(list(cutoff = boyce, metric = "BOYCE"))
    }
    list(cutoff = NA_real_, metric = NA_character_)
  })
}

present_suitability <- function(species, current_tif) {
  current_r <- terra::rast(current_tif)
  if (terra::nlyr(current_r) > 1L) {
    current_r <- terra::mean(current_r, na.rm = TRUE)
  }
  mx <- as.numeric(terra::minmax(current_r)[2])
  if (!is.na(mx) && mx <= 10) {
    sp_name <- gsub(" ", ".", species)
    proj_dir <- file.path(PROJECT_ROOT, OUT_MODELS, sp_name, "combined_med_final", sp_name, "proj_med_current")
    proj <- list.files(proj_dir, pattern = "\\.tif$", full.names = TRUE)
    proj <- proj[!grepl("ClampingMask|EMmean|ensemble", proj, ignore.case = TRUE)]
    if (length(proj)) {
      st <- terra::rast(proj[[1]])
      current_r <- terra::mean(st, na.rm = TRUE)
    }
  }
  current_r
}

suitable_mask <- function(r, cutoff) {
  vals <- terra::values(r, mat = FALSE)
  !is.na(vals) & vals >= cutoff
}

binary_centroid <- function(r, mask) {
  n <- sum(mask)
  if (!n) {
    return(list(lon = NA_real_, lat = NA_real_, n = 0L))
  }
  xy <- terra::xyFromCell(r, which(mask))
  list(lon = mean(xy[, 1]), lat = mean(xy[, 2]), n = as.integer(n))
}

great_circle_km <- function(lon1, lat1, lon2, lat2) {
  if (any(is.na(c(lon1, lat1, lon2, lat2)))) {
    return(NA_real_)
  }
  as.numeric(terra::distance(
    cbind(lon1, lat1),
    cbind(lon2, lat2),
    lonlat = TRUE,
    pairwise = TRUE
  )) / 1000
}

latitude_shift_km <- function(lon, lat_present, lat_2100) {
  if (any(is.na(c(lon, lat_present, lat_2100)))) {
    return(NA_real_)
  }
  km <- great_circle_km(lon, lat_present, lon, lat_2100)
  if (is.na(km)) {
    return(NA_real_)
  }
  if (lat_2100 < lat_present) -km else km
}

cutoff_lookup <- stats::setNames(cutoff_df$tss_cutoff, cutoff_df$species)
metric_lookup <- stats::setNames(cutoff_df$cutoff_metric, cutoff_df$species)

species_order <- unique(change_df$species)
rows <- vector("list", nrow(change_df))
mismatch <- character()

for (i in seq_along(species_order)) {
  species <- species_order[[i]]
  sp_name <- gsub(" ", ".", species)
  message(format(Sys.time(), "%H:%M:%S"), " GAINLOSS ", i, "/", length(species_order), " ", species)
  current_tif <- file.path(maps_root, sp_name, "combined_med_ensemble.tif")
  if (!file.exists(current_tif)) {
    mismatch <- c(mismatch, paste(species, "missing present map"))
    next
  }
  cutoff_info <- tryCatch(
    ensemble_suitability_cutoff(species),
    error = function(e) {
      message("CUTOFF ERROR ", species, " — ", conditionMessage(e))
      list(cutoff = NA_real_, metric = NA_character_)
    }
  )
  cutoff <- cutoff_info$cutoff
  cutoff_metric <- cutoff_info$metric
  saved_cutoff <- unname(cutoff_lookup[[species]])
  saved_metric <- unname(metric_lookup[[species]])
  if (is.null(cutoff) || is.na(cutoff)) {
    mismatch <- c(mismatch, paste(species, "missing cutoff"))
    next
  }
  if (!is.null(saved_metric) && !identical(as.character(cutoff_metric), as.character(saved_metric))) {
    mismatch <- c(mismatch, paste(species, "cutoff metric", cutoff_metric, "vs saved", saved_metric))
  }
  if (!is.null(saved_cutoff) && is.finite(saved_cutoff) && abs(cutoff - saved_cutoff) > 1e-6) {
    mismatch <- c(mismatch, paste(species, "cutoff", cutoff, "vs saved", saved_cutoff))
  }
  current_r <- present_suitability(species, current_tif)
  present_mask <- suitable_mask(current_r, cutoff)
  n_now <- sum(present_mask)
  present_cent <- binary_centroid(current_r, present_mask)

  sp_rows <- change_df[change_df$species == species, , drop = FALSE]
  for (j in seq_len(nrow(sp_rows))) {
    saved <- sp_rows[j, ]
    sc <- scenarios[[saved$scenario_slug]]
    if (is.null(sc)) {
      mismatch <- c(mismatch, paste(species, saved$scenario_slug, "unknown scenario"))
      next
    }
    future_tif <- file.path(maps_root, sp_name, "biooracle_2100", sc$folder, "combined_med_ensemble_2100.tif")
    if (!file.exists(future_tif)) {
      mismatch <- c(mismatch, paste(species, sc$rcp, "missing 2100 map"))
      next
    }
    future_r <- terra::rast(future_tif)
    if (!terra::compareGeom(future_r, current_r, stopOnError = FALSE)) {
      future_r <- terra::resample(future_r, current_r, method = "bilinear")
    }
    future_mask <- suitable_mask(future_r, cutoff)
    n_fut <- sum(future_mask)
    if (!identical(as.integer(n_now), as.integer(saved$suitable_cells_present)) ||
        !identical(as.integer(n_fut), as.integer(saved$suitable_cells_2100))) {
      mismatch <- c(
        mismatch,
        sprintf(
          "%s %s present %s vs saved %s; 2100 %s vs saved %s",
          species, sc$rcp, n_now, saved$suitable_cells_present, n_fut, saved$suitable_cells_2100
        )
      )
    }
    gain <- sum(!present_mask & future_mask)
    loss <- sum(present_mask & !future_mask)
    stable <- sum(present_mask & future_mask)
    pct_gain <- if (n_now > 0) gain / n_now * 100 else NA_real_
    pct_loss <- if (n_now > 0) loss / n_now * 100 else NA_real_
    future_cent <- binary_centroid(future_r, future_mask)
    shift_blank <- present_cent$n == 0L || future_cent$n == 0L
    shift_km <- if (shift_blank) {
      NA_real_
    } else {
      great_circle_km(present_cent$lon, present_cent$lat, future_cent$lon, future_cent$lat)
    }
    lat_km <- if (shift_blank) {
      NA_real_
    } else {
      latitude_shift_km(present_cent$lon, present_cent$lat, future_cent$lat)
    }
    blank_reason <- if (!shift_blank) {
      ""
    } else if (present_cent$n == 0L && future_cent$n == 0L) {
      "no suitable cells at present or in 2100"
    } else if (present_cent$n == 0L) {
      "no suitable cells at present"
    } else {
      "no suitable cells in 2100"
    }
    rows[[which(change_df$species == species & change_df$scenario_slug == saved$scenario_slug)[1]]] <- data.frame(
      species = species,
      scenario_slug = saved$scenario_slug,
      scenario_label = saved$scenario_label,
      rcp = saved$rcp,
      cutoff_metric = cutoff_metric,
      tss_cutoff = cutoff,
      suitable_cells_present = n_now,
      suitable_cells_2100 = n_fut,
      pct_change_suitable_area = saved$pct_change_suitable_area,
      gain_cells = gain,
      loss_cells = loss,
      stable_cells = stable,
      pct_gain = pct_gain,
      pct_loss = pct_loss,
      centroid_lon_present = present_cent$lon,
      centroid_lat_present = present_cent$lat,
      centroid_lon_2100 = future_cent$lon,
      centroid_lat_2100 = future_cent$lat,
      centroid_shift_km = shift_km,
      latitude_shift_km = lat_km,
      shift_blank_reason = blank_reason,
      stringsAsFactors = FALSE
    )
  }
}

if (length(mismatch)) {
  cat("CELL COUNT MISMATCHES\n")
  cat(paste(mismatch, collapse = "\n"), "\n")
  stop("Computed suitable-cell counts do not match the saved 2100 range-change table", call. = FALSE)
}

out <- do.call(rbind, rows)
out_path <- file.path(reports_dir, "biooracle_2100_range_gain_loss_centroid.csv")
utils::write.csv(out, out_path, row.names = FALSE)

mean_or_na <- function(x) if (all(is.na(x))) NA_real_ else mean(x, na.rm = TRUE)
median_or_na <- function(x) if (all(is.na(x))) NA_real_ else stats::median(x, na.rm = TRUE)

summary_rows <- lapply(c("optimistic", "central", "pessimistic"), function(slug) {
  d <- out[out$scenario_slug == slug, , drop = FALSE]
  shifted <- d[!is.na(d$centroid_shift_km), , drop = FALSE]
  data.frame(
    scenario_slug = slug,
    rcp = d$rcp[1],
    n_species = nrow(d),
    n_shift = nrow(shifted),
    n_shift_blank = sum(is.na(d$centroid_shift_km)),
    mean_gain_cells = mean_or_na(d$gain_cells),
    median_gain_cells = median_or_na(d$gain_cells),
    mean_loss_cells = mean_or_na(d$loss_cells),
    median_loss_cells = median_or_na(d$loss_cells),
    mean_stable_cells = mean_or_na(d$stable_cells),
    median_stable_cells = median_or_na(d$stable_cells),
    mean_pct_gain = mean_or_na(d$pct_gain),
    median_pct_gain = median_or_na(d$pct_gain),
    mean_pct_loss = mean_or_na(d$pct_loss),
    median_pct_loss = median_or_na(d$pct_loss),
    mean_pct_change_suitable_area = mean_or_na(d$pct_change_suitable_area),
    median_pct_change_suitable_area = median_or_na(d$pct_change_suitable_area),
    mean_centroid_shift_km = mean_or_na(d$centroid_shift_km),
    median_centroid_shift_km = median_or_na(d$centroid_shift_km),
    mean_latitude_shift_km = mean_or_na(d$latitude_shift_km),
    median_latitude_shift_km = median_or_na(d$latitude_shift_km),
    stringsAsFactors = FALSE
  )
})
summary_df <- do.call(rbind, summary_rows)
summary_path <- file.path(reports_dir, "biooracle_2100_range_gain_loss_centroid_summary.csv")
utils::write.csv(summary_df, summary_path, row.names = FALSE)

cross_path <- file.path(reports_dir, "cross_species_summary.csv")
cross <- utils::read.csv(cross_path, stringsAsFactors = FALSE)
cross <- cross[!grepl("^(rcp26|rcp45|rcp85)_(n_gainloss_species|n_shift|n_shift_blank|mean_gain_cells|median_gain_cells|mean_loss_cells|median_loss_cells|mean_stable_cells|median_stable_cells|mean_pct_gain|median_pct_gain|mean_pct_loss|median_pct_loss|mean_centroid_shift_km|median_centroid_shift_km|mean_latitude_shift_km|median_latitude_shift_km)$", cross$item), ]
add_items <- unlist(lapply(seq_len(nrow(summary_df)), function(i) {
  slug <- switch(summary_df$scenario_slug[i], optimistic = "rcp26", central = "rcp45", pessimistic = "rcp85")
  stats::setNames(
    c(
      summary_df$n_species[i],
      summary_df$n_shift[i],
      summary_df$n_shift_blank[i],
      summary_df$mean_gain_cells[i],
      summary_df$median_gain_cells[i],
      summary_df$mean_loss_cells[i],
      summary_df$median_loss_cells[i],
      summary_df$mean_stable_cells[i],
      summary_df$median_stable_cells[i],
      summary_df$mean_pct_gain[i],
      summary_df$median_pct_gain[i],
      summary_df$mean_pct_loss[i],
      summary_df$median_pct_loss[i],
      summary_df$mean_centroid_shift_km[i],
      summary_df$median_centroid_shift_km[i],
      summary_df$mean_latitude_shift_km[i],
      summary_df$median_latitude_shift_km[i]
    ),
    paste0(
      slug,
      c(
        "_n_gainloss_species",
        "_n_shift",
        "_n_shift_blank",
        "_mean_gain_cells",
        "_median_gain_cells",
        "_mean_loss_cells",
        "_median_loss_cells",
        "_mean_stable_cells",
        "_median_stable_cells",
        "_mean_pct_gain",
        "_median_pct_gain",
        "_mean_pct_loss",
        "_median_pct_loss",
        "_mean_centroid_shift_km",
        "_median_centroid_shift_km",
        "_mean_latitude_shift_km",
        "_median_latitude_shift_km"
      )
    )
  )
}))
cross <- rbind(
  cross,
  data.frame(item = names(add_items), value = as.numeric(add_items), stringsAsFactors = FALSE)
)
utils::write.csv(cross, cross_path, row.names = FALSE)

fmt <- function(x, digits = 2) {
  if (length(x) == 0 || is.na(x)) "NA" else format(round(as.numeric(x), digits), nsmall = digits, trim = TRUE, scientific = FALSE)
}
cat("RANGE GAIN LOSS CENTROID\n")
cat("species_with_2100_projection:", length(species_order), "\n")
cat("rows:", nrow(out), "\n")
for (i in seq_len(nrow(summary_df))) {
  s <- summary_df[i, ]
  cat(
    s$rcp,
    " n_species:", s$n_species,
    " n_shift:", s$n_shift,
    " n_shift_blank:", s$n_shift_blank,
    " mean_gain_cells:", fmt(s$mean_gain_cells),
    " median_gain_cells:", fmt(s$median_gain_cells),
    " mean_loss_cells:", fmt(s$mean_loss_cells),
    " median_loss_cells:", fmt(s$median_loss_cells),
    " mean_stable_cells:", fmt(s$mean_stable_cells),
    " median_stable_cells:", fmt(s$median_stable_cells),
    " mean_centroid_shift_km:", fmt(s$mean_centroid_shift_km),
    " median_centroid_shift_km:", fmt(s$median_centroid_shift_km),
    " mean_latitude_shift_km:", fmt(s$mean_latitude_shift_km),
    " median_latitude_shift_km:", fmt(s$median_latitude_shift_km),
    "\n"
  )
}
blank <- out[is.na(out$centroid_shift_km), c("species", "rcp", "shift_blank_reason")]
if (nrow(blank)) {
  cat("blank_shifts:\n")
  print(blank, row.names = FALSE)
} else {
  cat("blank_shifts: none\n")
}
cat("Wrote", out_path, "\n")
cat("Wrote", summary_path, "\n")
cat("Updated", cross_path, "\n")
