if (!exists("BIOORACLE_LAYERS", inherits = TRUE)) {
  source("R/config.R")
}

sdm_requested_layers <- function(layers = NULL) {
  if (is.null(layers)) layers <- SDM_PREDICTOR_LAYERS
  unique(as.character(layers))
}

#' Route SDM environmental stack to Copernicus + GEBCO or Bio-ORACLE (see ENV_SOURCE in config.R)
download_env_stack <- function(layers = NULL, bbox = STUDY_BBOX, ...) {
  if (!exists("ENV_SOURCE", inherits = TRUE)) {
    source("R/config.R")
  }
  layers <- sdm_requested_layers(layers)

  if (identical(ENV_SOURCE, "copernicus")) {
    if (!requireNamespace("terra", quietly = TRUE)) {
      stop("Install terra", call. = FALSE)
    }
    dir.create(ENV_DIR, recursive = TRUE, showWarnings = FALSE)

    source("R/download_copernicus.R")
    source("R/download_gebco.R")

    cmems_names <- intersect(layers, sdm_copernicus_layer_names())
    gebco_names <- intersect(layers, GEBCO_LAYERS)

    cmems <- NULL
    if (length(cmems_names) > 0L) {
      cli_ok <- copernicusmarine_cli_available()
      cred_ok <- copernicus_credentials_present()
      if (cli_ok && cred_ok) {
        cmems <- download_copernicus_stack(predictor_names = cmems_names, bbox = bbox, ...)
      } else {
        download_copernicus_stack(
          predictor_names = cmems_names,
          bbox = bbox,
          manifest_only = TRUE,
          ...
        )
        cache_path <- file.path(ENV_DIR, "copernicus_stack.tif")
        if (file.exists(cache_path)) {
          message("Using cached CMEMS stack: ", cache_path)
          cmems <- terra::rast(cache_path)
          keep <- intersect(names(cmems), cmems_names)
          if (length(keep) > 0L) {
            cmems <- cmems[[keep]]
          }
        }
      }
    }

    gebco <- NULL
    if (length(gebco_names) > 0L) {
      ref <- if (!is.null(cmems) && terra::nlyr(cmems) > 0L) cmems[[1L]] else NULL
      gebco <- download_gebco_stack(
        layer_names = gebco_names,
        bbox = bbox,
        reference = ref,
        force_stub = is.null(cmems)
      )
    }

    if (is.null(cmems) && is.null(gebco)) {
      stop(
        "No environmental layers available. CMEMS needs credentials or ",
        file.path(ENV_DIR, "copernicus_stack.tif"), "; GEBCO needs cache or stub.",
        call. = FALSE
      )
    }
    if (is.null(cmems)) {
      warning("CMEMS stack missing — GEBCO-only env (manifest written if no credentials).")
      stack <- gebco
    } else if (is.null(gebco)) {
      stack <- cmems
    } else {
      stack <- c(cmems, gebco)
    }

    order_names <- layers[layers %in% names(stack)]
    if (length(order_names) == 0L) {
      order_names <- names(stack)
    }
    stack <- stack[[order_names]]

    out_path <- file.path(ENV_DIR, "sdm_env_stack.tif")
    terra::writeRaster(stack, out_path, overwrite = TRUE)
    message("Wrote ", out_path, " (", paste(names(stack), collapse = ", "), ")")
    return(stack)
  }

  download_biooracle_stack(layers = layers, bbox = bbox)
}

#' Download Bio-ORACLE layers for study bbox via sdmpredictors (legacy / fallback)
download_biooracle_stack <- function(layers = NULL, bbox = STUDY_BBOX) {
  if (is.null(layers)) {
    layers <- BIOORACLE_LAYERS
  }
  dir.create(ENV_DIR, recursive = TRUE, showWarnings = FALSE)

  if (!requireNamespace("sdmpredictors", quietly = TRUE)) {
    stop("Install sdmpredictors", call. = FALSE)
  }

  message("Listing Bio-ORACLE layers...")
  avail <- tryCatch(
    sdmpredictors::list_layers(datasets = "Bio-ORACLE"),
    error = function(e) sdmpredictors::list_layers()
  )

  layer_codes <- intersect(layers, avail$layer_code)
  if (length(layer_codes) < length(layers)) {
    missing <- setdiff(layers, layer_codes)
    warning("Some layers not found in sdmpredictors: ", paste(missing, collapse = ", "))
  }
  if (length(layer_codes) == 0) {
    stop("No Bio-ORACLE layers resolved. Check BIOORACLE_LAYERS in config.R")
  }

  message("Downloading layers: ", paste(layer_codes, collapse = ", "))
  options(sdmpredictors_datadir = ENV_DIR)
  stacks <- sdmpredictors::load_layers(
    layercodes = layer_codes,
    datadir = ENV_DIR
  )
  # sdmpredictors returns raster::*; biomod2/terra need SpatRaster
  if (!inherits(stacks, "SpatRaster")) {
    stacks <- terra::rast(stacks)
  }
  if (!is.null(bbox)) {
    ext <- terra::ext(
      as.numeric(bbox$xmin), as.numeric(bbox$xmax),
      as.numeric(bbox$ymin), as.numeric(bbox$ymax)
    )
    stacks <- terra::crop(stacks, ext)
  }

  out_path <- file.path(ENV_DIR, "biooracle_stack.tif")
  terra::writeRaster(stacks, out_path, overwrite = TRUE)
  message("Wrote ", out_path)
  stacks
}