# Project saved combined_med_final biomod2 ensembles onto a new environmental stack.

combined_med_load_biomod_out <- function(model_dir, sp_name, modeling_id, suffix) {
  f <- file.path(sp_name, paste0(sp_name, ".", modeling_id, ".", suffix, ".out"))
  if (!file.exists(f)) {
    stop("Missing biomod2 output: ", f, call. = FALSE)
  }
  e <- new.env(parent = emptyenv())
  load(f, envir = e)
  obj <- e[[ls(e)[1]]]
  if (inherits(obj, "BIOMOD.stored.objects")) {
    return(biomod2::load_stored_object(obj))
  }
  obj
}

combined_med_manual_future_mean <- function(sp_name, modeling_id, env_future, proj_name) {
  built_dir <- file.path(sp_name, "models", modeling_id)
  model_files <- list.files(built_dir, full.names = TRUE)
  model_files <- model_files[!grepl("EMmean|ensemble", basename(model_files), ignore.case = TRUE)]
  if (!length(model_files)) {
    stop("No saved single models for manual projection", call. = FALSE)
  }
  layers <- list()
  for (mf in model_files) {
    e <- new.env(parent = emptyenv())
    load(mf, envir = e)
    obj <- e[[basename(mf)]]
    if (is.null(obj)) obj <- e[[ls(e)[1]]]
    fit <- biomod2::get_formal_model(obj)
    alg <- if (grepl("MAXNET", basename(mf))) "MAXNET" else "GLM"
    pred <- terra::predict(
      env_future,
      fit,
      fun = function(model, data, alg = alg) {
        data <- as.data.frame(data)
        if (identical(alg, "MAXNET")) {
          as.numeric(stats::predict(model, newdata = data, clamp = TRUE, type = "logistic"))
        } else {
          as.numeric(stats::predict(model, newdata = data, type = "response"))
        }
      },
      alg = alg,
      na.rm = TRUE
    )
    mx <- as.numeric(terra::minmax(pred)[2])
    if (!is.na(mx) && mx <= 1.5) {
      pred <- pred * 1000
    }
    layers[[length(layers) + 1L]] <- pred
  }
  r_mean <- terra::mean(terra::rast(layers), na.rm = TRUE)
  names(r_mean) <- "EMmean_manual"
  proj_dir <- file.path(sp_name, paste0("proj_", proj_name))
  dir.create(proj_dir, recursive = TRUE, showWarnings = FALSE)
  out_tif <- file.path(proj_dir, paste0(proj_name, "_EMmean_manual.tif"))
  terra::writeRaster(r_mean, out_tif, overwrite = TRUE)
  normalizePath(out_tif, winslash = "/", mustWork = TRUE)
}

#' @return Character path to ensemble projection GeoTIFF, or NA.
combined_med_project_future_from_disk <- function(
    species,
    env_future,
    proj_name,
    modeling_id = "combined_med_final") {
  sp_name <- gsub(" ", ".", species)
  model_dir <- file.path(PROJECT_ROOT, OUT_MODELS, sp_name, modeling_id)
  if (!dir.exists(model_dir)) {
    stop("No combined model directory: ", model_dir, call. = FALSE)
  }
  with_biomod_workdir(model_dir, {
    bm.mod <- combined_med_load_biomod_out(model_dir, sp_name, modeling_id, "models")
    if (!inherits(bm.mod, "BIOMOD.models.out")) {
      stop("Expected BIOMOD.models.out after load", call. = FALSE)
    }
    bm.proj <- tryCatch(
      biomod2::BIOMOD_Projection(
        bm.mod = bm.mod,
        proj.name = proj_name,
        new.env = env_future,
        models.chosen = "all",
        nb.cpu = 1L
      ),
      error = function(e) e
    )
    if (inherits(bm.proj, "error")) {
      return(combined_med_manual_future_mean(sp_name, modeling_id, env_future, proj_name))
    }
    proj_dir <- file.path(getwd(), sp_name, paste0("proj_", proj_name))
    ens_path <- file.path(sp_name, paste0(sp_name, ".", modeling_id, ".ensemble.models.out"))
    if (file.exists(ens_path)) {
      bm.em <- combined_med_load_biomod_out(model_dir, sp_name, modeling_id, "ensemble.models")
      if (!inherits(bm.em, "BIOMOD.ensemble.models.out")) {
        stop("Expected BIOMOD.ensemble.models.out after load", call. = FALSE)
      }
      bm.em.proj <- biomod2::BIOMOD_EnsembleForecasting(
        bm.em = bm.em,
        bm.proj = bm.proj,
        models.chosen = "all",
        nb.cpu = 1L
      )
      found <- find_ensemble_projection_tif(proj_dir) %||% find_ensemble_projection_tif(model_dir)
      return(normalizePath(found, winslash = "/", mustWork = TRUE))
    }
    # Same fallback used when the combined-Med ensemble fit failed: mean of single-model projections.
    stack_tif <- list.files(proj_dir, pattern = "\\.tif$", full.names = TRUE, ignore.case = TRUE)
    stack_tif <- stack_tif[!grepl("ClampingMask|ensemble|EMmean", stack_tif, ignore.case = TRUE)]
    if (!length(stack_tif)) {
      stop("No single-model projection GeoTIFF for fallback mean", call. = FALSE)
    }
    r_stack <- terra::rast(stack_tif)
    r_mean <- if (terra::nlyr(r_stack) > 1L) terra::mean(r_stack, na.rm = TRUE) else r_stack
    names(r_mean) <- "EMmean_manual"
    out_tif <- file.path(proj_dir, paste0(proj_name, "_EMmean_manual.tif"))
    terra::writeRaster(r_mean, out_tif, overwrite = TRUE)
    normalizePath(out_tif, winslash = "/", mustWork = TRUE)
  })
}

biooracle_2100_delta_maps <- function(current_r, future_r) {
  delta <- future_r - current_r
  names(delta) <- "delta_suitability"
  denom <- terra::ifel(current_r < 1e-6, 1e-6, current_r)
  pct <- (future_r - current_r) / denom * 100
  names(pct) <- "pct_change_suitability"
  list(delta = delta, pct = pct)
}

biooracle_delta_map_png <- function(r, out_png, title, col = NULL) {
  png(out_png, width = 1400, height = 900, res = 120)
  on.exit(grDevices::dev.off(), add = TRUE)
  if (is.null(col)) {
    terra::plot(r, main = title)
  } else {
    terra::plot(r, main = title, col = col)
  }
  invisible(TRUE)
}