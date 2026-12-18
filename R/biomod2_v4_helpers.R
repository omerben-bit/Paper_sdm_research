# biomod2 >= 4.2 API helpers

is_smoke_run <- function() {
  isTRUE(get0("SMOKE_RUN", ifnotfound = FALSE))
}

sdm_reports_dir <- function() {
  if (is_smoke_run()) "outputs/reports/smoke" else "outputs/reports"
}

sdm_maps_dir <- function() {
  if (is_smoke_run()) "outputs/maps/smoke" else get0("OUT_MAPS", ifnotfound = "outputs/maps")
}

sdm_report_suffix <- function() {
  if (is_smoke_run()) "_smoke" else ""
}

#' Remove depth-related raster bands from expl.var when SDM_USE_OCCURRENCE_DEPTH is FALSE.
sdm_filter_expl_var <- function(env) {
  use_depth <- exists("SDM_USE_OCCURRENCE_DEPTH", inherits = TRUE) &&
    isTRUE(SDM_USE_OCCURRENCE_DEPTH)
  if (use_depth || !inherits(env, "SpatRaster")) {
    return(env)
  }
  nms <- names(env)
  drop <- grepl(
    "^(depth|depth_m|occurrence_depth|minimumDepth|maximumDepth|SOcurated_depth)",
    nms,
    ignore.case = TRUE
  )
  if (!any(drop)) {
    return(env)
  }
  message(
    "SDM_USE_OCCURRENCE_DEPTH=FALSE: dropping expl.var bands: ",
    paste(nms[drop], collapse = ", ")
  )
  env[[which(!drop)]]
}

#' @param pres data.frame with columns x, y (WGS84)
biomod2_format_sdm_data <- function(pres, env, sp_name) {
  if (!exists("SDM_PRESENCE_ONLY", inherits = TRUE)) {
    SDM_PRESENCE_ONLY <- FALSE
  }
  if (!exists("SDM_BACKGROUND_POINTS", inherits = TRUE)) {
    SDM_BACKGROUND_POINTS <- 10000L
  }
  env <- sdm_filter_expl_var(env)

  n_bg <- as.integer(SDM_BACKGROUND_POINTS)
  n_cells <- terra::ncell(env)
  n_bg <- min(n_bg, max(1000L, n_cells))

  if (isTRUE(SDM_PRESENCE_ONLY)) {
    message(
      "Presence-only mode: presences + ", n_bg,
      " background points (MaxEnt-style); GLM off."
    )
    biomod2::BIOMOD_FormatingData(
      resp.var = rep(1L, nrow(pres)),
      expl.var = env,
      resp.xy = pres[, c("x", "y")],
      resp.name = sp_name,
      PA.strategy = "random",
      PA.nb.rep = 1L,
      PA.nb.absences = n_bg,
      filter.raster = TRUE
    )
  } else {
    biomod2::BIOMOD_FormatingData(
      resp.var = rep(1L, nrow(pres)),
      expl.var = env,
      resp.xy = pres[, c("x", "y")],
      resp.name = sp_name,
      PA.strategy = "random",
      PA.nb.rep = 1L,
      PA.nb.absences = min(2L * nrow(pres), 10000L),
      filter.raster = TRUE
    )
  }
}

biomod2_sdm_models <- function() {
  po <- exists("SDM_PRESENCE_ONLY", inherits = TRUE) && isTRUE(SDM_PRESENCE_ONLY)
  if (po) c("MAXNET") else c("GLM", "MAXNET")
}

biomod2_sdm_metrics <- function() {
  po <- exists("SDM_PRESENCE_ONLY", inherits = TRUE) && isTRUE(SDM_PRESENCE_ONLY)
  if (po) c("BOYCE", "ROC") else c("TSS")
}

biomod2_run_single_models <- function(bm.format, modeling.id = "gbif_models") {
  cv_rep <- if (is_smoke_run()) 1L else 2L
  vimp <- if (is_smoke_run()) 1L else 3L
  biomod2::BIOMOD_Modeling(
    bm.format = bm.format,
    modeling.id = modeling.id,
    models = biomod2_sdm_models(),
    CV.strategy = "random",
    CV.nb.rep = cv_rep,
    CV.perc = 0.8,
    CV.do.full.models = FALSE,
    OPT.strategy = "bigboss",
    metric.eval = biomod2_sdm_metrics(),
    var.import = vimp,
    nb.cpu = 1L,
    seed.val = 42L
  )
}

biomod2_project_and_ensemble <- function(bm.mod, env, proj.name = "current") {
  metrics <- biomod2_sdm_metrics()
  bm.proj <- biomod2::BIOMOD_Projection(
    bm.mod = bm.mod,
    proj.name = proj.name,
    new.env = env,
    models.chosen = "all",
    nb.cpu = 1L
  )
  bm.em <- biomod2::BIOMOD_EnsembleModeling(
    bm.mod = bm.mod,
    models.chosen = "all",
    em.by = "all",
    em.algo = "EMmean",
    metric.select = metrics[1L],
    metric.eval = metrics,
    var.import = 3L,
    nb.cpu = 1L,
    seed.val = 42L
  )
  bm.em.proj <- biomod2::BIOMOD_EnsembleForecasting(
    bm.em = bm.em,
    bm.proj = bm.proj,
    models.chosen = "all",
    nb.cpu = 1L
  )
  list(single.proj = bm.proj, ensemble.mod = bm.em, ensemble.proj = bm.em.proj)
}

find_ensemble_projection_tif <- function(search_root) {
  for (pat in c("ensemble", "EMmean", "EMmean_manual", "proj_current")) {
    tifs <- list.files(
      search_root,
      pattern = paste0(pat, ".*\\.tif$"),
      full.names = TRUE,
      recursive = TRUE,
      ignore.case = TRUE
    )
    if (length(tifs)) return(tifs[[1L]])
  }
  tifs <- list.files(search_root, pattern = "\\.tif$", full.names = TRUE, recursive = TRUE)
  if (length(tifs)) tifs[[1L]] else NULL
}

with_biomod_workdir <- function(work_dir, expr) {
  owd <- getwd()
  dir.create(work_dir, recursive = TRUE, showWarnings = FALSE)
  on.exit(setwd(owd), add = TRUE)
  setwd(work_dir)
  force(expr)
}

sdm_run_subdir <- function() {
  if (is_smoke_run()) return("gbif_smoke_run")
  po <- exists("SDM_PRESENCE_ONLY", inherits = TRUE) && isTRUE(SDM_PRESENCE_ONLY)
  if (po) "gbif_po_run" else "gbif_run"
}

sdm_modeling_id <- function() {
  if (is_smoke_run()) return("gbif_smoke_maxnet")
  po <- exists("SDM_PRESENCE_ONLY", inherits = TRUE) && isTRUE(SDM_PRESENCE_ONLY)
  if (po) "gbif_po_maxnet" else "gbif_models"
}