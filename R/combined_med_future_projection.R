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
    bm.em <- combined_med_load_biomod_out(model_dir, sp_name, modeling_id, "ensemble.models")
    if (!inherits(bm.em, "BIOMOD.ensemble.models.out")) {
      stop("Expected BIOMOD.ensemble.models.out after load", call. = FALSE)
    }
    bm.proj <- biomod2::BIOMOD_Projection(
      bm.mod = bm.mod,
      proj.name = proj_name,
      new.env = env_future,
      models.chosen = "all",
      nb.cpu = 1L
    )
    bm.em.proj <- biomod2::BIOMOD_EnsembleForecasting(
      bm.em = bm.em,
      bm.proj = bm.proj,
      models.chosen = "all",
      nb.cpu = 1L
    )
    proj_dir <- file.path(getwd(), sp_name, paste0("proj_", proj_name))
    find_ensemble_projection_tif(proj_dir) %||% find_ensemble_projection_tif(model_dir)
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