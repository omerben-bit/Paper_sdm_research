#!/usr/bin/env Rscript
# Redraw combined-Med EMmean maps whose saved raster is a small integer count.
# Replots from the saved 0-1000 single-model projection. Does not stretch the old PNG.
# Usage: Rscript R/redraw_combined_med_integer_maps.R
#        Rscript R/redraw_combined_med_integer_maps.R species="Merluccius merluccius"

source("R/config.R")
setwd(PROJECT_ROOT)
source("R/biomod2_v4_helpers_spatial.R")
source("R/combined_med_pa_builder.R")

suppressPackageStartupMessages(library(terra))

args <- commandArgs(trailingOnly = TRUE)
only_species <- NULL
for (a in args) {
  if (grepl("^species=", a)) {
    only_species <- trimws(strsplit(sub("^species=", "", a), ",", fixed = TRUE)[[1]])
  }
}

reports_dir <- file.path(PROJECT_ROOT, "outputs/reports")
media_dir <- file.path(reports_dir, "media")
maps_root <- file.path(PROJECT_ROOT, OUT_MAPS)
store_root <- Sys.getenv(
  "SPATIAL_CV_STORE_ROOT",
  unset = "C:/Users/omerb/AppData/Local/Cursor/AgentStores/cursor_agent_stores/bc-90874986-9bef-494a-b3e6-b5cc1b9c7cc0/files"
)
dest_dirs <- unique(c(
  media_dir,
  file.path(dirname(PROJECT_ROOT), "media"),
  file.path(store_root, "media"),
  file.path(store_root, "docs", "media")
))
for (d in dest_dirs) dir.create(d, recursive = TRUE, showWarnings = FALSE)

fit <- utils::read.csv(file.path(reports_dir, "combined_med_fit_summary.csv"), stringsAsFactors = FALSE)
species_list <- fit$species[fit$status == "ok"]
if (!is.null(only_species)) {
  species_list <- intersect(species_list, only_species)
}

plot_emmean <- function(r, pa_pres, out_png, title) {
  png(out_png, width = 1400, height = 900, res = 120)
  on.exit(grDevices::dev.off(), add = TRUE)
  terra::plot(r, main = title, range = c(0, 1000))
  if (!is.null(pa_pres) && nrow(pa_pres)) {
    graphics::points(pa_pres$x, pa_pres$y, pch = 16, cex = 0.25, col = "#00cccc80")
  }
  invisible(TRUE)
}

rows <- list()
for (i in seq_along(species_list)) {
  species <- species_list[[i]]
  sid <- gsub(" ", ".", species)
  current_tif <- file.path(maps_root, sid, "combined_med_ensemble.tif")
  if (!file.exists(current_tif)) next
  current_r <- terra::rast(current_tif)
  if (terra::nlyr(current_r) != 1L) next
  cur_max <- as.numeric(terra::minmax(current_r)[2])
  if (is.na(cur_max) || cur_max > 10) next

  proj_tif <- file.path(
    PROJECT_ROOT, OUT_MODELS, sid, "combined_med_final", sid,
    "proj_med_current", paste0("proj_med_current_", sid, ".tif")
  )
  if (!file.exists(proj_tif)) {
    message("MISSING projection ", species)
    next
  }
  proj_r <- terra::rast(proj_tif)
  proj_max <- max(terra::minmax(proj_r), na.rm = TRUE)
  if (is.na(proj_max) || proj_max <= 10) {
    message("SKIP projection not on 0-1000 scale ", species, " max=", proj_max)
    next
  }
  emmean <- terra::mean(proj_r, na.rm = TRUE)
  names(emmean) <- "EMmean"

  built <- tryCatch(build_combined_med_pa_table(species), error = function(e) NULL)
  pa_pres <- NULL
  if (!is.null(built) && isTRUE(built$ok) && nrow(built$pa)) {
    pa_pres <- built$pa[built$pa$presence == 1L, , drop = FALSE]
  }

  png_name <- paste0("combined_med_", sid, "_suitability.png")
  out_png <- file.path(media_dir, png_name)
  plot_emmean(
    emmean,
    pa_pres,
    out_png,
    paste0(species, " — combined Mediterranean suitability (EMmean)")
  )
  for (d in dest_dirs) {
    dest <- file.path(d, png_name)
    if (!identical(normalizePath(out_png, winslash = "/", mustWork = TRUE),
                   normalizePath(dest, winslash = "/", mustWork = FALSE))) {
      file.copy(out_png, dest, overwrite = TRUE)
    }
  }
  em_max <- as.numeric(terra::minmax(emmean)[2])
  message(
    format(Sys.time(), "%H:%M:%S"),
    " REDRAW ", i, "/", length(species_list), " ", species,
    " integer_max=", cur_max,
    " emmean_max=", round(em_max, 1),
    " pres=", if (is.null(pa_pres)) 0L else nrow(pa_pres)
  )
  rows[[length(rows) + 1L]] <- data.frame(
    species = species,
    integer_max = cur_max,
    projection_layers = terra::nlyr(proj_r),
    emmean_max = em_max,
    n_presences = if (is.null(pa_pres)) 0L else nrow(pa_pres),
    png = out_png,
    stringsAsFactors = FALSE
  )
}

out <- if (length(rows)) do.call(rbind, rows) else data.frame()
log_path <- file.path(reports_dir, "combined_med_integer_map_redraw.csv")
utils::write.csv(out, log_path, row.names = FALSE)
message("Redrew ", nrow(out), " maps -> ", log_path)
