# Bio-ORACLE v2.2 future (2100) layers via sdmpredictors — align to CMEMS SDM grid.
if (!exists("STUDY_BBOX", inherits = TRUE)) {
  source("R/config.R")
}

#' Scenario map: central ≈ RCP4.5 (~SSP2-4.5), optimistic RCP2.6, pessimistic RCP8.5.
BIOORACLE_2100_SCENARIOS <- list(
  central = list(
    slug = "rcp45",
    label = "Central — RCP4.5 (~SSP2-4.5)",
    rcp = "RCP45",
    biooracle_version = "BO22"
  ),
  optimistic = list(
    slug = "rcp26",
    label = "Optimistic — RCP2.6",
    rcp = "RCP26",
    biooracle_version = "BO22"
  ),
  pessimistic = list(
    slug = "rcp85",
    label = "Pessimistic — RCP8.5",
    rcp = "RCP85",
    biooracle_version = "BO22"
  )
)

biooracle_future_layer_code <- function(base_current, rcp, year = 2100L, version = "BO22") {
  if (!requireNamespace("sdmpredictors", quietly = TRUE)) {
    stop("Install sdmpredictors", call. = FALSE)
  }
  fut <- sdmpredictors::get_future_layers(
    current_layer_codes = base_current,
    scenario = rcp,
    year = as.integer(year)
  )
  if (!nrow(fut)) {
    stop("No future layer for ", base_current, " scenario ", rcp, " year ", year, call. = FALSE)
  }
  hit <- fut$layer_code[grepl(paste0("^", version), fut$layer_code)]
  if (length(hit)) {
    return(hit[1L])
  }
  fut$layer_code[1L]
}

biooracle_future_dir <- function() {
  file.path(ENV_DIR, "biooracle_future")
}

#' Download Bio-ORACLE 2100 temperature layers; return layer codes used.
biooracle_download_2100_temperature <- function(scenario_slug, bbox = STUDY_BBOX, force = FALSE) {
  sc <- BIOORACLE_2100_SCENARIOS[[scenario_slug]]
  if (is.null(sc)) {
    stop("Unknown scenario slug: ", scenario_slug, call. = FALSE)
  }
  dir.create(biooracle_future_dir(), recursive = TRUE, showWarnings = FALSE)
  layer_codes <- c(
    surface = biooracle_future_layer_code("BO22_tempmean_ss", sc$rcp),
    bottom = biooracle_future_layer_code("BO22_tempmean_bdmean", sc$rcp)
  )
  message(
    "Bio-ORACLE 2100 ", sc$label, " layers: ",
    paste(layer_codes, collapse = ", ")
  )
  options(sdmpredictors_datadir = biooracle_future_dir())
  old_timeout <- getOption("timeout")
  if (is.null(old_timeout)) old_timeout <- 60L
  options(timeout = max(600L, as.integer(old_timeout)))
  on.exit(options(timeout = old_timeout), add = TRUE)
  raw_path <- file.path(biooracle_future_dir(), paste0("biooracle_2100_", sc$slug, "_raw.tif"))
  if (file.exists(raw_path) && !isTRUE(force)) {
    message("Using cached raw stack: ", raw_path)
    r <- terra::rast(raw_path)
    names(r) <- c("bo_tempmean_ss", "bo_tempmean_bdmean")
    return(list(layers = layer_codes, rasters = r, path = raw_path))
  }
  stacks <- NULL
  for (attempt in seq_len(3L)) {
    stacks <- tryCatch(
      sdmpredictors::load_layers(layercodes = unname(layer_codes), datadir = biooracle_future_dir()),
      error = function(e) e
    )
    if (!inherits(stacks, "error")) {
      break
    }
    message("Bio-ORACLE download attempt ", attempt, " failed: ", conditionMessage(stacks))
    Sys.sleep(5L * attempt)
  }
  if (inherits(stacks, "error")) {
    stop(stacks)
  }
  if (!inherits(stacks, "SpatRaster")) {
    stacks <- terra::rast(stacks)
  }
  names(stacks) <- c("bo_tempmean_ss", "bo_tempmean_bdmean")
  if (!is.null(bbox)) {
    ext <- terra::ext(
      as.numeric(bbox$xmin), as.numeric(bbox$xmax),
      as.numeric(bbox$ymin), as.numeric(bbox$ymax)
    )
    stacks <- terra::crop(stacks, ext)
  }
  terra::writeRaster(stacks, raw_path, overwrite = TRUE)
  list(layers = layer_codes, rasters = stacks, path = raw_path)
}

#' Build full SDM predictor stack for 2100: Bio-ORACLE temp on thetao/tob; CMEMS held for nppv/o2/mlotst; static GEBCO.
build_biooracle_2100_sdm_env_stack <- function(
    scenario_slug,
    reference_path = file.path(ENV_DIR, "sdm_env_stack.tif"),
    bbox = STUDY_BBOX,
    force = FALSE) {
  if (!requireNamespace("terra", quietly = TRUE)) {
    stop("Install terra", call. = FALSE)
  }
  sc <- BIOORACLE_2100_SCENARIOS[[scenario_slug]]
  ref <- terra::rast(reference_path)
  if (!is.null(bbox)) {
    ext <- terra::ext(
      as.numeric(bbox$xmin), as.numeric(bbox$xmax),
      as.numeric(bbox$ymin), as.numeric(bbox$ymax)
    )
    ref <- terra::crop(ref, ext)
  }
  dl <- biooracle_download_2100_temperature(scenario_slug, bbox = bbox, force = force)
  bo <- dl$rasters
  thetao_f <- terra::resample(bo[["bo_tempmean_ss"]], ref[[1]], method = "bilinear")
  names(thetao_f) <- "thetao"
  tob_f <- terra::resample(bo[["bo_tempmean_bdmean"]], ref[["tob"]], method = "bilinear")
  names(tob_f) <- "tob"

  stack <- ref
  stack[["thetao"]] <- thetao_f
  stack[["tob"]] <- tob_f

  out_path <- file.path(biooracle_future_dir(), paste0("sdm_env_stack_2100_", sc$slug, ".tif"))
  terra::writeRaster(stack, out_path, overwrite = TRUE)
  manifest_path <- file.path(biooracle_future_dir(), "manifest_2100.csv")
  manifest_row <- data.frame(
    scenario_slug = scenario_slug,
    rcp = sc$rcp,
    label = sc$label,
    biooracle_layers = paste(unname(dl$layers), collapse = ";"),
    stack_path = out_path,
    stringsAsFactors = FALSE
  )
  if (file.exists(manifest_path)) {
    old <- utils::read.csv(manifest_path, stringsAsFactors = FALSE)
    old <- old[old$scenario_slug != scenario_slug, , drop = FALSE]
    all_cols <- union(names(old), names(manifest_row))
    for (nm in setdiff(all_cols, names(old))) old[[nm]] <- NA
    for (nm in setdiff(all_cols, names(manifest_row))) manifest_row[[nm]] <- NA
    manifest_row <- rbind(old[all_cols], manifest_row[all_cols])
  }
  utils::write.csv(manifest_row, manifest_path, row.names = FALSE)
  meta <- list(
    scenario = sc,
    biooracle_layers = dl$layers,
    replaced = c("thetao", "tob"),
    held_current = setdiff(names(ref), c("thetao", "tob")),
    npp_o2_note = paste(
      "Bio-ORACLE has no 2100 ppmean_ss / dissoxmean_ss in sdmpredictors;",
      "nppv and o2 remain CMEMS climatology from", reference_path
    ),
    resampling = "bilinear terra::resample to sdm_env_stack.tif grid",
    out_path = out_path
  )
  list(stack = stack, meta = meta, path = out_path)
}

biooracle_build_all_2100_stacks <- function(force = FALSE) {
  stats <- lapply(names(BIOORACLE_2100_SCENARIOS), function(slug) {
    built <- build_biooracle_2100_sdm_env_stack(slug, force = force)
    data.frame(
      scenario_slug = slug,
      path = built$path,
      stringsAsFactors = FALSE
    )
  })
  manifest_path <- file.path(biooracle_future_dir(), "manifest_2100.csv")
  utils::write.csv(do.call(rbind, stats), manifest_path, row.names = FALSE)
  message("Wrote ", manifest_path)
  invisible(stats)
}