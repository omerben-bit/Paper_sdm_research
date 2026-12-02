# Copernicus Marine (CMEMS) environmental download for 2D SDM
# Requires: copernicusmarine CLI + Marine Service credentials (or ~/.copernicusmarine).

if (!exists("COPERNICUS_LAYERS", inherits = TRUE)) {
  source("R/config.R")
}

sdm_copernicus_layer_names <- function(predictor_names = SDM_PREDICTOR_LAYERS) {
  intersect(predictor_names, vapply(COPERNICUS_LAYERS, function(x) x$raster_name, character(1)))
}

#' Locate copernicusmarine on PATH
copernicusmarine_cli_available <- function() {
  nzchar(Sys.which("copernicusmarine"))
}

#' Heuristic: env vars or Toolbox credentials file
copernicus_credentials_present <- function() {
  user_ok <- nzchar(Sys.getenv("COPERNICUSMARINE_SERVICE_USERNAME")) &&
    nzchar(Sys.getenv("COPERNICUSMARINE_SERVICE_PASSWORD"))
  file_ok <- file.exists(path.expand("~/.copernicusmarine")) ||
    file.exists(path.expand("~/.copernicusmarine-credentials"))
  isTRUE(user_ok) || isTRUE(file_ok)
}

#' Write JSON manifest with exact subset commands (runs without credentials)
write_copernicus_manifest <- function(
    layers = COPERNICUS_LAYERS,
    bbox = STUDY_BBOX,
    out_path = file.path(COPERNICUS_ENV_DIR, "copernicus_download_manifest.json")) {
  if (!requireNamespace("jsonlite", quietly = TRUE)) {
    stop("Install jsonlite for manifest output", call. = FALSE)
  }
  dir.create(dirname(out_path), recursive = TRUE, showWarnings = FALSE)

  layer_specs <- lapply(layers, function(L) {
    cmd <- c(
      "copernicusmarine", "subset",
      "--dataset-id", L$dataset_id,
      "--variable", L$variable,
      "--minimum-longitude", as.character(bbox$xmin),
      "--maximum-longitude", as.character(bbox$xmax),
      "--minimum-latitude", as.character(bbox$ymin),
      "--maximum-latitude", as.character(bbox$ymax),
      "--start-datetime", COPERNICUS_SUBSET_START,
      "--end-datetime", COPERNICUS_SUBSET_END,
      "--output-directory", COPERNICUS_ENV_DIR,
      "--output-filename", paste0(L$raster_name, ".nc"),
      "--force-download"
    )
    if (!is.null(L$depth_min_m) && !is.null(L$depth_max_m)) {
      cmd <- c(
        cmd,
        "--minimum-depth", as.character(L$depth_min_m),
        "--maximum-depth", as.character(L$depth_max_m)
      )
    }
    list(
      raster_name = L$raster_name,
      variable = L$variable,
      product_id = COPERNICUS_PRODUCTS[[L$product]]$product_id,
      dataset_id = L$dataset_id,
      role = L$role,
      subset_command = paste(cmd, collapse = " ")
    )
  })

  manifest <- list(
    generated_utc = format(Sys.time(), tz = "UTC", usetz = TRUE),
    env_source = "copernicus",
    bbox = bbox,
    products = COPERNICUS_PRODUCTS,
    predictor_raster_names = vapply(layers, function(x) x$raster_name, character(1)),
    temporal_subset = list(start = COPERNICUS_SUBSET_START, end = COPERNICUS_SUBSET_END),
    note = paste(
      "Subset monthly CMEMS files for the study bbox, then compute temporal mean",
      "(see aggregate_nc_time_mean). For SDM climatology, use a multi-year window",
      "and document aggregation (mean vs min/max)."
    ),
    layers = layer_specs
  )

  jsonlite::write_json(manifest, out_path, pretty = TRUE, auto_unbox = TRUE)
  message("Wrote manifest (no download): ", out_path)
  invisible(manifest)
}

aggregate_nc_time_mean <- function(nc_path, var_name, layer_label) {
  if (!requireNamespace("terra", quietly = TRUE)) {
    stop("Install terra for NetCDF raster handling", call. = FALSE)
  }
  # CMEMS NetCDF: mean over time dimension; keep first depth level if present
  r_all <- terra::rast(nc_path, subds = var_name)
  if (terra::nlyr(r_all) > 1L) {
    r_mean <- terra::app(r_all, mean, na.rm = TRUE)
  } else {
    r_mean <- r_all
  }
  names(r_mean) <- layer_label
  r_mean
}

download_copernicus_layer <- function(layer, bbox = STUDY_BBOX, force = FALSE) {
  out_nc <- file.path(COPERNICUS_ENV_DIR, paste0(layer$raster_name, ".nc"))
  if (file.exists(out_nc) && !isTRUE(force)) {
    message("Using existing ", out_nc)
    return(out_nc)
  }

  args <- c(
    "subset",
    "--dataset-id", layer$dataset_id,
    "--variable", layer$variable,
    "--minimum-longitude", bbox$xmin,
    "--maximum-longitude", bbox$xmax,
    "--minimum-latitude", bbox$ymin,
    "--maximum-latitude", bbox$ymax,
    "--start-datetime", COPERNICUS_SUBSET_START,
    "--end-datetime", COPERNICUS_SUBSET_END,
    "--output-directory", COPERNICUS_ENV_DIR,
    "--output-filename", basename(out_nc)
  )
  if (!is.null(layer$depth_min_m) && !is.null(layer$depth_max_m)) {
    args <- c(
      args,
      "--minimum-depth", layer$depth_min_m,
      "--maximum-depth", layer$depth_max_m
    )
  }

  message(
    "CMEMS subset: ", layer$variable, " (",
    COPERNICUS_PRODUCTS[[layer$product]]$product_id, ")"
  )
  status <- system2("copernicusmarine", args, stdout = TRUE, stderr = TRUE)
  exit <- attr(status, "status")
  if (!is.null(exit) && exit != 0L) {
    stop(
      "copernicusmarine subset failed for ", layer$raster_name,
      "\n", paste(status, collapse = "\n"),
      call. = FALSE
    )
  }
  if (!file.exists(out_nc)) {
    # Toolbox may drop files with timestamp suffix; pick newest match
    cand <- list.files(
      COPERNICUS_ENV_DIR,
      pattern = paste0("^", layer$raster_name),
      full.names = TRUE
    )
    cand <- cand[grepl("\\.nc$", cand)]
    if (length(cand) == 0) {
      stop("Expected NetCDF not found after subset: ", out_nc, call. = FALSE)
    }
    file.rename(cand[which.max(file.info(cand)$mtime)], out_nc)
  }
  out_nc
}

#' Download CMEMS predictors and build a multi-layer GeoTIFF for biomod2/terra
download_copernicus_stack <- function(
    predictor_names = NULL,
    bbox = STUDY_BBOX,
    smoke_test_only = FALSE,
    manifest_only = FALSE) {
  if (is.null(predictor_names)) {
    predictor_names <- sdm_copernicus_layer_names()
  }
  dir.create(COPERNICUS_ENV_DIR, recursive = TRUE, showWarnings = FALSE)
  suppressPackageStartupMessages({
    if (!requireNamespace("terra", quietly = TRUE)) {
      stop("Install terra", call. = FALSE)
    }
    if (!requireNamespace("jsonlite", quietly = TRUE)) {
      stop("Install jsonlite (for manifest)", call. = FALSE)
    }
  })

  layers <- COPERNICUS_LAYERS[
    vapply(COPERNICUS_LAYERS, function(x) x$raster_name %in% predictor_names, logical(1))
  ]
  if (length(layers) == 0) {
    stop("No layers match predictor_names", call. = FALSE)
  }

  cli_ok <- copernicusmarine_cli_available()
  cred_ok <- copernicus_credentials_present()

  if (!cli_ok || !cred_ok) {
    message(
      "Copernicus CLI or credentials missing (cli=", cli_ok, ", creds=", cred_ok, "). ",
      "Writing manifest only; install: pip install copernicusmarine; ",
      "then copernicusmarine login"
    )
    write_copernicus_manifest(layers = layers, bbox = bbox)
    if (isTRUE(manifest_only)) {
      return(invisible(NULL))
    }
    stop(
      "CMEMS download skipped. See ",
      file.path(COPERNICUS_ENV_DIR, "copernicus_download_manifest.json"),
      call. = FALSE
    )
  }

  if (isTRUE(smoke_test_only)) {
    layers <- layers[1L]
    message("Smoke test: downloading first predictor only (", layers[[1]]$raster_name, ")")
  }

  nc_paths <- lapply(layers, download_copernicus_layer, bbox = bbox)
  rasters <- Map(
    function(L, p) aggregate_nc_time_mean(p, L$variable, L$raster_name),
    layers,
    nc_paths
  )

  # Harmonise grid: resample BGC (0.25 deg) to PHY temperature grid
  ref <- rasters[[1]]
  if (length(rasters) > 1L) {
    for (i in seq_along(rasters)) {
      if (i > 1L && !terra::compareGeom(rasters[[i]], ref, stopOnError = FALSE)) {
        rasters[[i]] <- terra::resample(rasters[[i]], ref, method = "bilinear")
      }
    }
  }

  stacks <- do.call(c, rasters)
  names(stacks) <- vapply(layers, function(x) x$raster_name, character(1))

  out_path <- file.path(ENV_DIR, "copernicus_stack.tif")
  dir.create(ENV_DIR, recursive = TRUE, showWarnings = FALSE)
  terra::writeRaster(stacks, out_path, overwrite = TRUE)
  message("Wrote ", out_path, " (", paste(names(stacks), collapse = ", "), ")")
  stacks
}

#' Smoke-test manifest generation (always safe without credentials)
copernicus_smoke_manifest <- function(bbox = STUDY_BBOX, predictor_names = SDM_PREDICTOR_LAYERS) {
  cmems_names <- sdm_copernicus_layer_names(predictor_names)
  pred_layers <- COPERNICUS_LAYERS[
    vapply(COPERNICUS_LAYERS, function(x) x$raster_name %in% cmems_names, logical(1))
  ]
  write_copernicus_manifest(layers = pred_layers, bbox = bbox)
}