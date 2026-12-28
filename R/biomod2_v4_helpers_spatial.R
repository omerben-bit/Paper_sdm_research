# Spatial block CV (k=5) with precomputed fold_id — biomod2 v4 user-defined CV.

if (!exists("sdm_filter_expl_var", mode = "function")) {
  source("R/biomod2_v4_helpers.R")
}

SPATIAL_CV_K <- 5L

project_path <- function(...) {
  root <- get0("PROJECT_ROOT", ifnotfound = getwd())
  file.path(root, ...)
}

spatial_cv_join_key <- function(x, y, digits = 6L) {
  paste(round(as.numeric(x), digits), round(as.numeric(y), digits), sep = "_")
}

#' Load cached env stack; subset predictors and Mediterranean bbox.
load_sdm_env_stack <- function(bbox = STUDY_BBOX, env_path = project_path(ENV_DIR, "sdm_env_stack.tif")) {
  if (!file.exists(env_path)) {
    message("Missing ", env_path, " — calling download_env_stack()")
    source("R/download_biooracle.R")
    return(download_env_stack(bbox = bbox))
  }
  env <- terra::rast(env_path)
  keep <- intersect(SDM_PREDICTOR_LAYERS, names(env))
  missing <- setdiff(SDM_PREDICTOR_LAYERS, names(env))
  if (length(missing)) {
    warning(
      "Env stack missing layers (Copernicus?): ",
      paste(missing, collapse = ", "),
      " — using: ",
      paste(keep, collapse = ", ")
    )
  }
  if (!length(keep)) {
    stop("No SDM_PREDICTOR_LAYERS present in ", env_path, call. = FALSE)
  }
  env <- env[[keep]]
  env <- terra::crop(
    env,
    terra::ext(
      as.numeric(bbox$xmin), as.numeric(bbox$xmax),
      as.numeric(bbox$ymin), as.numeric(bbox$ymax)
    )
  )
  sdm_filter_expl_var(env)
}

#' Attach fold_id from spatial_cv_folds CSV to occurrence table (x/y columns).
join_spatial_folds <- function(pts, folds_path, species_col = "scientificName") {
  folds <- readr::read_csv(folds_path, show_col_types = FALSE) %>%
    dplyr::rename(x = decimalLongitude, y = decimalLatitude) %>%
    dplyr::mutate(.join_key = spatial_cv_join_key(x, y))

  fold_lut <- folds %>%
    dplyr::group_by(.join_key) %>%
    dplyr::slice(1) %>%
    dplyr::ungroup()

  if (species_col %in% names(pts) && species_col %in% names(folds)) {
    fold_lut <- folds %>%
      dplyr::group_by(.data[[species_col]], .join_key) %>%
      dplyr::slice(1) %>%
      dplyr::ungroup()
    pts <- pts %>% dplyr::mutate(.join_key = spatial_cv_join_key(x, y))
    out <- pts %>%
      dplyr::left_join(
        fold_lut %>% dplyr::select(dplyr::all_of(species_col), .join_key, fold_id),
        by = c(species_col, ".join_key"),
        relationship = "many-to-one"
      )
  } else {
    pts <- pts %>% dplyr::mutate(.join_key = spatial_cv_join_key(x, y))
    out <- pts %>%
      dplyr::left_join(
        fold_lut %>% dplyr::select(.join_key, fold_id),
        by = ".join_key",
        relationship = "many-to-one"
      )
  }
  out %>% dplyr::select(-.join_key)
}

assign_fold_from_blocks <- function(x, y, blocks_geojson) {
  if (!grepl("^[A-Za-z]:", blocks_geojson) && !grepl("^/", blocks_geojson)) {
    blocks_geojson <- project_path(blocks_geojson)
  }
  if (!file.exists(blocks_geojson) || !requireNamespace("sf", quietly = TRUE)) {
    return(rep(NA_integer_, length(x)))
  }
  pts <- sf::st_as_sf(
    data.frame(x = x, y = y),
    coords = c("x", "y"),
    crs = 4326
  )
  blocks <- sf::st_read(blocks_geojson, quiet = TRUE)
  j <- sf::st_join(pts, blocks[, "fold_id"], join = sf::st_within, left = TRUE)
  as.integer(j$fold_id)
}

#' GBIF presence-only points with fold_id (Med bbox).
load_gbif_presence_folds <- function(
    target_species,
    folds_path = project_path("data/processed/spatial_cv_folds_gbif.csv")
) {
  if (!requireNamespace("arrow", quietly = TRUE)) {
    utils::install.packages("arrow", repos = "https://cloud.r-project.org")
  }
  slug <- gsub(" ", "_", target_species)
  species_paths <- c(
    file.path(project_path(RAW_GBIF_DIR), paste0(slug, ".parquet")),
    file.path(project_path(RAW_GBIF_DIR), paste0(slug, "_partial.parquet"))
  )
  species_paths <- species_paths[file.exists(species_paths)]
  gbif_paths <- if (length(species_paths)) {
    species_paths
  } else {
    list.files(project_path(RAW_GBIF_DIR), pattern = "\\.parquet$", full.names = TRUE)
  }
  if (!length(gbif_paths)) {
    stop("No GBIF parquet in ", RAW_GBIF_DIR, call. = FALSE)
  }

  gbif_keep <- c(
    "scientificName", "focus_species", "decimalLongitude", "decimalLatitude",
    "species"
  )
  read_one <- function(p) {
    x <- arrow::read_parquet(p)
    x <- x[, intersect(gbif_keep, names(x)), drop = FALSE]
    if ("focus_species" %in% names(x)) {
      x$scientificName <- dplyr::coalesce(x$focus_species, x$scientificName)
    } else if ("species" %in% names(x)) {
      x$scientificName <- dplyr::coalesce(x$species, x$scientificName)
    }
    x
  }
  # Avoid column name `species` in filter (parquet has species col → shadows target arg).
  df <- dplyr::bind_rows(lapply(gbif_paths, read_one)) %>%
    dplyr::filter(.data$scientificName == .env$target_species) %>%
    dplyr::filter(is.finite(.data$decimalLongitude), is.finite(.data$decimalLatitude))

  if (isTRUE(GBIF_LIMIT_TO_STUDY_BBOX)) {
    df <- df %>%
      dplyr::filter(
        .data$decimalLongitude >= STUDY_BBOX$xmin,
        .data$decimalLongitude <= STUDY_BBOX$xmax,
        .data$decimalLatitude >= STUDY_BBOX$ymin,
        .data$decimalLatitude <= STUDY_BBOX$ymax
      )
  }

  pts <- df %>%
    dplyr::transmute(
      scientificName = .env$target_species,
      x = .data$decimalLongitude,
      y = .data$decimalLatitude
    )

  pts <- join_spatial_folds(pts, folds_path) %>%
    dplyr::filter(!is.na(.data$fold_id))

  if (nrow(pts) < MIN_RECORDS) {
    stop("Too few GBIF presences with folds for ", target_species, ": ", nrow(pts), call. = FALSE)
  }
  if (nrow(pts) > MAX_RECORDS) {
    set.seed(42)
    pts <- dplyr::slice_sample(pts, n = MAX_RECORDS)
    message("Subsampled GBIF to MAX_RECORDS=", MAX_RECORDS)
  }
  pts
}

sample_background_xy <- function(env, n, seed = 42L) {
  set.seed(seed)
  n <- min(as.integer(n), terra::ncell(env))
  pts <- terra::spatSample(env[[1L]], size = n, method = "random", xy = TRUE, na.rm = TRUE)
  as.data.frame(pts)
}

#' Presence-only as explicit 1/0 (pseudo-background), for spatial block CV with MAXNET.
biomod2_format_po_data <- function(
    pres,
    env,
    sp_name,
    n_bg = SDM_BACKGROUND_POINTS,
    blocks_geojson = project_path("data/processed/spatial_cv_blocks_gbif.geojson")
) {
  env <- sdm_filter_expl_var(env)
  n_bg <- min(as.integer(n_bg), max(1000L, terra::ncell(env)))

  bg <- sample_background_xy(env, n_bg)
  names(bg)[1:2] <- c("x", "y")
  bg$presence <- 0L
  bg$fold_id <- assign_fold_from_blocks(bg$x, bg$y, blocks_geojson)

  pres <- pres %>%
    dplyr::mutate(presence = 1L)

  comb <- dplyr::bind_rows(
    pres[, c("x", "y", "fold_id", "presence")],
    bg[, c("x", "y", "fold_id", "presence")]
  )

  bm <- biomod2::BIOMOD_FormatingData(
    resp.var = as.integer(comb$presence),
    expl.var = env,
    resp.xy = comb[, c("x", "y")],
    resp.name = sp_name,
    filter.raster = TRUE
  )
  list(bm.format = bm, calib_pts = comb)
}

#' Subset PA rows to those retained in biomod2 formatted data (same join keys).
align_pa_to_biomod_format <- function(bm.format, pa) {
  sd <- biomod2::get_species_data(bm.format)
  if (nrow(pa) == nrow(sd)) {
    return(pa)
  }
  pa <- pa %>%
    dplyr::mutate(.join_key = spatial_cv_join_key(.data$x, .data$y))
  sd_keys <- spatial_cv_join_key(sd$x, sd$y)
  pa[match(sd_keys, pa$.join_key), , drop = FALSE] %>%
    dplyr::select(-.join_key)
}

biomod2_format_pa_data <- function(pa, env, sp_name, filter.raster = TRUE) {
  env <- sdm_filter_expl_var(env)
  biomod2::BIOMOD_FormatingData(
    resp.var = as.integer(pa$presence),
    expl.var = env,
    resp.xy = pa[, c("x", "y")],
    resp.name = sp_name,
    filter.raster = filter.raster
  )
}

#' Map formatted biomod rows to fold_id; pseudo-absences → NA (always calib).
match_fold_ids_to_biomod <- function(
    bm.format,
    pts_with_folds,
    blocks_geojson = NULL,
    presence_only = TRUE
) {
  sd <- biomod2::get_species_data(bm.format)
  sp_col <- setdiff(names(sd), c("x", "y", names(sd)[grepl("^PA", names(sd))]))
  resp_col <- sp_col[1L]
  pres_idx <- which(sd[[resp_col]] == 1)
  abs_idx <- which(sd[[resp_col]] == 0)
  pa_col <- grep("^PA", names(sd), value = TRUE)[1L]
  if (is.na(pa_col)) pa_col <- "PA1"

  if (nrow(pts_with_folds) == nrow(sd) && "fold_id" %in% names(pts_with_folds)) {
    return(list(
      fold_id = as.integer(pts_with_folds$fold_id),
      pa_col = pa_col,
      species_data = sd,
      resp_col = resp_col,
      pres_idx = pres_idx,
      abs_idx = abs_idx
    ))
  }

  pts <- pts_with_folds %>%
    dplyr::mutate(.join_key = spatial_cv_join_key(x, y))
  sd$.join_key <- spatial_cv_join_key(sd$x, sd$y)

  # Consume unused calibration rows so repeated hauls at the same xy keep
  # distinct fold_id values (Israel night stratified fallback). Unique-xy
  # slice(1) would collapse those folds after biomod2 drops NA env rows.
  fold_id <- rep(NA_integer_, nrow(sd))
  if ("fold_id" %in% names(pts) && nrow(pts)) {
    used <- rep(FALSE, nrow(pts))
    for (i in seq_len(nrow(sd))) {
      cand <- which(!used & pts$.join_key == sd$.join_key[i])
      if (!length(cand)) next
      used[cand[[1L]]] <- TRUE
      fold_id[i] <- as.integer(pts$fold_id[cand[[1L]]])
    }
  }

  # Pseudo-absences and presences dropped by biomod2 cell dedup may not join to calib_pts;
  # assign fold from spatial blocks for any row still missing fold_id.
  na_idx <- which(is.na(fold_id))
  if (length(na_idx) && !is.null(blocks_geojson)) {
    fold_id[na_idx] <- assign_fold_from_blocks(
      sd$x[na_idx], sd$y[na_idx], blocks_geojson
    )
  }

  list(
    fold_id = fold_id,
    pa_col = pa_col,
    species_data = sd,
    resp_col = resp_col,
    pres_idx = pres_idx,
    abs_idx = abs_idx
  )
}

#' biomod2 user.defined CV table: each RUNk holds out spatial fold k (FALSE = eval).
spatial_cv_user_table <- function(
    bm.format,
    pts_with_folds,
    k = SPATIAL_CV_K,
    blocks_geojson = NULL,
    presence_only = TRUE
) {
  meta <- match_fold_ids_to_biomod(
    bm.format,
    pts_with_folds,
    blocks_geojson = blocks_geojson,
    presence_only = presence_only
  )
  n <- nrow(meta$species_data)
  template <- biomod2::bm_CrossValidation(
    bm.format = bm.format,
    strategy = "kfold",
    nb.rep = 1L,
    k = k
  )
  cols <- colnames(template)[seq_len(k)]
  cv <- matrix(TRUE, nrow = n, ncol = length(cols))
  colnames(cv) <- cols
  for (i in seq_along(cols)) {
    hold <- which(meta$fold_id == i)
    if (length(hold)) cv[hold, i] <- FALSE
  }
  as.data.frame(cv)
}

spatial_cv_metric_set <- function(presence_only) {
  roc_metric <- "ROC"
  if (requireNamespace("biomod2", quietly = TRUE)) {
    v <- as.character(utils::packageVersion("biomod2"))
    if (utils::compareVersion(v, "4.3.0") >= 0) {
      roc_metric <- "AUCroc"
    }
  }
  if (isTRUE(presence_only)) c("BOYCE", roc_metric) else c("TSS", roc_metric)
}

spatial_cv_algo_package_available <- function(algo) {
  switch(
    algo,
    RF = requireNamespace("randomForest", quietly = TRUE),
    XGBOOST = requireNamespace("xgboost", quietly = TRUE),
    GAM = requireNamespace("mgcv", quietly = TRUE) || requireNamespace("gam", quietly = TRUE),
    TRUE
  )
}

spatial_cv_filter_available_models <- function(models) {
  ok <- vapply(models, spatial_cv_algo_package_available, logical(1L))
  if (any(!ok)) {
    message(
      "Spatial CV: skipping models (install optional packages): ",
      paste(models[!ok], collapse = ", ")
    )
  }
  models[ok]
}

#' Model IDs for spatial block CV (biomod2 short names).
#' @param presence_only GBIF-style PO (1/0 with pseudo-background) vs PA.
#' @param extra If NULL, reads option `SPATIAL_CV_EXTRA_MODELS` (default FALSE when unset).
spatial_cv_models <- function(presence_only, extra = NULL) {
  if (is.null(extra)) {
    extra <- isTRUE(get0("SPATIAL_CV_EXTRA_MODELS", ifnotfound = FALSE))
  }
  if (!isTRUE(extra)) {
    return(if (isTRUE(presence_only)) c("MAXNET") else c("GLM", "MAXNET"))
  }
  models <- if (isTRUE(presence_only)) {
    # XGBOOST omitted on PO path (heavier; same binary type as PA in biomod2).
    c("MAXNET", "RF", "GAM")
  } else {
    c("GLM", "MAXNET", "RF", "XGBOOST", "GAM")
  }
  spatial_cv_filter_available_models(models)
}

#' Fit GLM/MAXNET on every calibration row. No k-fold split and no hold-out scores.
biomod2_run_full_sample <- function(
    bm.format,
    modeling.id,
    presence_only = FALSE,
    var.import = 0L
) {
  sd <- biomod2::get_species_data(bm.format)
  cv_tab <- data.frame("_allData_allRun" = rep(TRUE, nrow(sd)), check.names = FALSE)
  metrics <- spatial_cv_metric_set(presence_only)
  models <- spatial_cv_models(presence_only)
  biomod2::BIOMOD_Modeling(
    bm.format = bm.format,
    modeling.id = modeling.id,
    models = models,
    CV.strategy = "user.defined",
    CV.user.table = cv_tab,
    CV.do.full.models = TRUE,
    OPT.strategy = "bigboss",
    metric.eval = metrics,
    var.import = var.import,
    nb.cpu = 1L,
    seed.val = 42L
  )
}

biomod2_run_spatial_cv <- function(
    bm.format,
    pts_with_folds,
    modeling.id,
    presence_only = TRUE,
    k = SPATIAL_CV_K,
    var.import = 3L,
    blocks_geojson = NULL
) {
  cv_tab <- spatial_cv_user_table(
    bm.format,
    pts_with_folds,
    k = k,
    blocks_geojson = blocks_geojson,
    presence_only = presence_only
  )
  metrics <- spatial_cv_metric_set(presence_only)
  models <- spatial_cv_models(presence_only)

  biomod2::BIOMOD_Modeling(
    bm.format = bm.format,
    modeling.id = modeling.id,
    models = models,
    CV.strategy = "user.defined",
    CV.user.table = cv_tab,
    CV.do.full.models = FALSE,
    OPT.strategy = "bigboss",
    metric.eval = metrics,
    var.import = var.import,
    nb.cpu = 1L,
    seed.val = 42L
  )
}

#' Long-format evaluation table with parsed fold (RUN) and summary stats.
spatial_cv_eval_to_long <- function(bm.mod, source, species, sp_name) {
  ev <- tryCatch(
    as.data.frame(biomod2::get_evaluations(bm.mod)),
    error = function(e) {
      message("get_evaluations failed: ", conditionMessage(e))
      data.frame()
    }
  )
  if (is.null(ev) || !nrow(ev)) {
    return(data.frame())
  }
  mcol <- intersect("metric.eval", names(ev))
  if (length(mcol)) {
    ev$metric.eval <- sub("^AUCroc$", "ROC", ev$metric.eval)
  }
  ev$source <- source
  ev$species <- species
  ev$sp_name <- sp_name

  if ("Eval.event" %in% names(ev)) {
    ev$cv_run <- gsub("^RUN", "", ev$Eval.event)
    ev$fold_id <- suppressWarnings(as.integer(ev$cv_run))
  } else if ("Validation" %in% names(ev)) {
    ev$fold_id <- NA_integer_
  }
  ev
}

spatial_cv_validation_value_col <- function(d) {
  intersect(c("validation", "Testing.data", "testing.data"), names(d))[1L]
}

spatial_cv_validation_algo_col <- function(d) {
  if ("algo" %in% names(d)) {
    return("algo")
  }
  if ("Model" %in% names(d)) {
    return("Model")
  }
  NULL
}

spatial_cv_validation_metric_col <- function(d) {
  if ("metric.eval" %in% names(d)) {
    return("metric.eval")
  }
  if ("Metric" %in% names(d)) {
    return("Metric")
  }
  if ("metric" %in% names(d)) {
    return("metric")
  }
  NULL
}

spatial_cv_validation_run_col <- function(d) {
  if ("run" %in% names(d)) {
    return("run")
  }
  if ("Eval.event" %in% names(d)) {
    return("Eval.event")
  }
  NULL
}

spatial_cv_is_rstudio <- function() {
  if (!interactive()) {
    return(FALSE)
  }
  if (identical(Sys.getenv("RSTUDIO"), "1")) {
    return(TRUE)
  }
  requireNamespace("rstudioapi", quietly = TRUE) && rstudioapi::isAvailable()
}

spatial_cv_console_table <- function(x, title = NULL) {
  if (!is.null(title) && nzchar(title)) {
    cat("\n", title, "\n", sep = "")
  }
  if (is.null(x) || !nrow(x)) {
    message("(no rows)")
    return(invisible(NULL))
  }
  rownames(x) <- NULL
  num_cols <- vapply(x, is.numeric, logical(1L))
  if (any(num_cols)) {
    x[num_cols] <- lapply(x[num_cols], function(v) round(v, 3))
  }
  if (requireNamespace("knitr", quietly = TRUE)) {
    print(knitr::kable(x, format = "simple"))
  } else {
    print(x, row.names = FALSE)
  }
  invisible(x)
}

spatial_cv_maybe_view_dfs <- function(named_dfs, max_views = 3L) {
  if (!spatial_cv_is_rstudio() || !length(named_dfs)) {
    return(invisible(NULL))
  }
  if (!requireNamespace("rstudioapi", quietly = TRUE)) {
    return(invisible(NULL))
  }
  i <- 0L
  for (nm in names(named_dfs)) {
    df <- named_dfs[[nm]]
    if (is.null(df) || !is.data.frame(df) || !nrow(df)) next
    rstudioapi::View(df, title = nm)
    i <- i + 1L
    if (i >= max_views) break
  }
  invisible(NULL)
}

spatial_cv_metric_key_order <- function(keys, source = NULL) {
  pref <- if (identical(source, "gbif")) {
    c(
      "MAXNET_BOYCE", "MAXNET_ROC",
      "RF_BOYCE", "RF_ROC",
      "GAM_BOYCE", "GAM_ROC",
      "KUMO_BOYCE", "KUMO_ROC"
    )
  } else if (identical(source, "medits") || identical(source, "obis")) {
    c(
      "GLM_TSS", "GLM_ROC",
      "MAXNET_TSS", "MAXNET_ROC",
      "RF_TSS", "RF_ROC",
      "XGBOOST_TSS", "XGBOOST_ROC",
      "GAM_TSS", "GAM_ROC",
      "KUMO_TSS", "KUMO_ROC"
    )
  } else {
    character()
  }
  c(intersect(pref, keys), setdiff(sort(keys), pref))
}

#' Wide per-fold validation (validation metric only) + mean row for console.
spatial_cv_fold_validation_wide <- function(long, source = NULL) {
  if (is.null(long) || !nrow(long)) {
    return(NULL)
  }
  val_col <- spatial_cv_validation_value_col(long)
  algo_col <- spatial_cv_validation_algo_col(long)
  metric_col <- spatial_cv_validation_metric_col(long)
  run_col <- spatial_cv_validation_run_col(long)
  if (is.null(val_col) || !length(val_col) || is.null(algo_col) || is.null(metric_col) || is.null(run_col)) {
    return(NULL)
  }
  d <- long
  d$.fold <- gsub("^RUN", "", as.character(d[[run_col]]))
  d$.key <- paste(d[[algo_col]], d[[metric_col]], sep = "_")
  d$.val <- as.numeric(d[[val_col]])
  keys <- spatial_cv_metric_key_order(unique(d$.key), source)
  folds <- sort(unique(d$.fold))
  mat <- matrix(NA_real_, nrow = length(folds), ncol = length(keys), dimnames = list(folds, keys))
  for (i in seq_len(nrow(d))) {
    r <- match(d$.fold[i], folds)
    c <- match(d$.key[i], keys)
    if (!is.na(r) && !is.na(c)) mat[r, c] <- d$.val[i]
  }
  out <- as.data.frame(mat, stringsAsFactors = FALSE)
  out$fold <- rownames(out)
  out <- out[, c("fold", keys), drop = FALSE]
  mean_row <- c(list(fold = "mean"), as.list(colMeans(out[, keys, drop = FALSE], na.rm = TRUE)))
  out <- rbind(out, as.data.frame(mean_row, stringsAsFactors = FALSE))
  out
}

spatial_cv_print_species_fold_validation <- function(long, source, species) {
  wide <- spatial_cv_fold_validation_wide(long, source = source)
  if (is.null(wide)) {
    return(invisible(NULL))
  }
  spatial_cv_console_table(
    wide,
    title = paste0("Spatial CV validation | ", source, " | ", species)
  )
}

spatial_cv_merged_summary_compact <- function(merged) {
  if (is.null(merged) || !nrow(merged)) {
    return(NULL)
  }
  val_col <- spatial_cv_validation_value_col(merged)
  algo_col <- spatial_cv_validation_algo_col(merged)
  metric_col <- spatial_cv_validation_metric_col(merged)
  if (is.null(val_col) || is.null(algo_col) || is.null(metric_col)) {
    return(NULL)
  }
  if (!requireNamespace("dplyr", quietly = TRUE)) {
    return(NULL)
  }
  suppressPackageStartupMessages(library(dplyr))
  merged %>%
    dplyr::group_by(.data$species, .data$source, .data[[algo_col]], .data[[metric_col]]) %>%
    dplyr::summarise(
      mean_val = mean(as.numeric(.data[[val_col]]), na.rm = TRUE),
      sd_val = stats::sd(as.numeric(.data[[val_col]]), na.rm = TRUE),
      n_folds = dplyr::n(),
      .groups = "drop"
    ) %>%
    dplyr::arrange(.data$species, .data[[algo_col]], .data[[metric_col]])
}

spatial_cv_print_merged_source_summary <- function(merged, source) {
  compact <- spatial_cv_merged_summary_compact(merged)
  if (is.null(compact) || !nrow(compact)) {
    return(invisible(NULL))
  }
  spatial_cv_console_table(
    compact,
    title = paste0("Spatial CV merged summary (mean per fold) | ", source)
  )
  invisible(compact)
}

spatial_cv_vi_pick_metric <- function(d) {
  pref <- c("maxnet_abs_beta_sum_pct", "glm_abs_coef_sum_pct", "biomod2_var_imp")
  for (m in pref) {
    if (m %in% d$importance_metric) {
      return(m)
    }
  }
  d$importance_metric[1L]
}

spatial_cv_vi_top_for_chunk <- function(vi_df, top_n = 5L) {
  d <- vi_df[vi_df$fold == "mean_across_folds", , drop = FALSE]
  if (!nrow(d)) {
    return(NULL)
  }
  pieces <- list()
  comb <- unique(d[, c("source", "species", "model"), drop = FALSE])
  for (i in seq_len(nrow(comb))) {
    sub <- d[
      d$source == comb$source[i] &
        d$species == comb$species[i] &
        d$model == comb$model[i],
      ,
      drop = FALSE
    ]
    met <- spatial_cv_vi_pick_metric(sub)
    sub <- sub[sub$importance_metric == met, , drop = FALSE]
    if (!nrow(sub)) next
    sub <- sub[order(-sub$value), , drop = FALSE]
    n_show <- if (nrow(sub) <= 7L) nrow(sub) else top_n
    sub <- utils::head(sub, n_show)
    sub <- sub[, c("variable", "value", "importance_metric"), drop = FALSE]
    sub$source <- comb$source[i]
    sub$species <- comb$species[i]
    sub$model <- comb$model[i]
    pieces[[length(pieces) + 1L]] <- sub
  }
  if (!length(pieces)) {
    return(NULL)
  }
  out <- do.call(rbind, pieces)
  out[, c("source", "species", "model", "variable", "value", "importance_metric")]
}

spatial_cv_print_variable_importance_top <- function(vi_df, title = "Spatial CV variable importance (mean across folds)") {
  top <- spatial_cv_vi_top_for_chunk(vi_df)
  if (is.null(top) || !nrow(top)) {
    return(invisible(NULL))
  }
  comb <- unique(top[, c("source", "species", "model"), drop = FALSE])
  for (i in seq_len(nrow(comb))) {
    sub <- top[
      top$source == comb$source[i] &
        top$species == comb$species[i] &
        top$model == comb$model[i],
      ,
      drop = FALSE
    ]
    spatial_cv_console_table(
      sub[, c("variable", "value", "importance_metric"), drop = FALSE],
      title = paste0(
        title, " | ", comb$source[i], " | ", comb$species[i], " | ", comb$model[i]
      )
    )
  }
  invisible(top)
}

spatial_cv_vi_summary_one_row_per_species <- function(vi_df) {
  top <- spatial_cv_vi_top_for_chunk(vi_df, top_n = 1L)
  if (is.null(top) || !nrow(top)) {
    return(NULL)
  }
  top[, c("source", "species", "model", "variable", "value"), drop = FALSE]
}

#' Dry-run console output from saved CSVs (no biomod2 fit).
spatial_cv_demo_console_from_reports <- function(
    reports_dir = project_path("outputs/reports"),
    species_id = "Boops.boops"
) {
  per_gbif <- file.path(reports_dir, paste0("spatial_cv_gbif_", species_id, "_per_fold.csv"))
  if (file.exists(per_gbif)) {
    long <- utils::read.csv(per_gbif, stringsAsFactors = FALSE)
    spatial_cv_print_species_fold_validation(long, "gbif", long$species[1L])
  }
  per_med <- file.path(reports_dir, paste0("spatial_cv_medits_", species_id, "_per_fold.csv"))
  if (file.exists(per_med)) {
    long <- utils::read.csv(per_med, stringsAsFactors = FALSE)
    spatial_cv_print_species_fold_validation(long, "medits", long$species[1L])
  }
  for (src in c("gbif", "medits", "obis")) {
    merged_path <- file.path(reports_dir, paste0("spatial_cv_", src, "_all_species.csv"))
    if (file.exists(merged_path)) {
      spatial_cv_print_merged_source_summary(utils::read.csv(merged_path, stringsAsFactors = FALSE), src)
    }
  }
  vi_path <- file.path(reports_dir, "spatial_cv_variable_importance.csv")
  if (file.exists(vi_path)) {
    spatial_cv_print_variable_importance_top(utils::read.csv(vi_path, stringsAsFactors = FALSE))
  }
  invisible(TRUE)
}

spatial_cv_console_finish <- function(
    reports_dir = project_path("outputs/reports"),
    merged_gbif = NULL,
    merged_medits = NULL,
    merged_obis = NULL
) {
  views <- list()
  append_compact <- function(compact) {
    if (is.null(compact) || !nrow(compact)) {
      return(invisible(NULL))
    }
    if (is.null(views$spatial_cv_validation_summary)) {
      views$spatial_cv_validation_summary <<- compact
    } else {
      views$spatial_cv_validation_summary <<- rbind(
        views$spatial_cv_validation_summary,
        compact
      )
    }
    invisible(NULL)
  }
  if (!is.null(merged_gbif) && nrow(merged_gbif)) {
    append_compact(spatial_cv_merged_summary_compact(merged_gbif))
  }
  if (!is.null(merged_medits) && nrow(merged_medits)) {
    append_compact(spatial_cv_merged_summary_compact(merged_medits))
  }
  if (!is.null(merged_obis) && nrow(merged_obis)) {
    append_compact(spatial_cv_merged_summary_compact(merged_obis))
  }
  vi_path <- file.path(reports_dir, "spatial_cv_variable_importance.csv")
  if (file.exists(vi_path)) {
    vi <- utils::read.csv(vi_path, stringsAsFactors = FALSE)
    vi_sum <- spatial_cv_vi_summary_one_row_per_species(vi)
    if (!is.null(vi_sum) && nrow(vi_sum)) {
      views$spatial_cv_vi_top_predictor <- vi_sum
    }
  }
  spatial_cv_maybe_view_dfs(views, max_views = 3L)
  invisible(views)
}

spatial_cv_merge_species_reports <- function(source, species_list = NULL, reports_dir = project_path("outputs/reports")) {
  paths <- list.files(
    reports_dir,
    pattern = paste0("^spatial_cv_", source, "_.*_per_fold\\.csv$"),
    full.names = TRUE
  )
  if (!length(paths)) {
    return(invisible(NULL))
  }
  all <- lapply(paths, function(p) {
    d <- utils::read.csv(p)
    d$report_file <- basename(p)
    d
  })
  merged <- do.call(rbind, all)
  out <- file.path(reports_dir, paste0("spatial_cv_", source, "_all_species.csv"))
  utils::write.csv(merged, out, row.names = FALSE)
  message("Wrote ", out)
  spatial_cv_print_merged_source_summary(merged, source)
  invisible(merged)
}

spatial_cv_write_reports <- function(
    bm.mod,
    source,
    species,
    sp_name,
    reports_dir = project_path("outputs/reports")
) {
  dir.create(reports_dir, recursive = TRUE, showWarnings = FALSE)
  long <- spatial_cv_eval_to_long(bm.mod, source, species, sp_name)
  if (!nrow(long)) {
    warning("No evaluations for ", species, " (", source, ") — models may have been skipped")
    return(invisible(NULL))
  }

  per_fold <- file.path(
    reports_dir,
    paste0("spatial_cv_", source, "_", sp_name, "_per_fold.csv")
  )
  utils::write.csv(long, per_fold, row.names = FALSE)

  metric_col <- if ("Metric" %in% names(long)) "Metric" else if ("metric" %in% names(long)) "metric" else NULL
  val_col <- intersect(c("Testing.data", "validation", "Validation"), names(long))[1L]

  if (!is.null(metric_col) && length(val_col) && nzchar(val_col) && val_col %in% names(long)) {
    if (!requireNamespace("dplyr", quietly = TRUE)) {
      utils::install.packages("dplyr", repos = "https://cloud.r-project.org")
    }
    suppressPackageStartupMessages(library(dplyr))
    summ <- long %>%
      dplyr::group_by(.data$species, .data$source, .data$Model, .data[[metric_col]]) %>%
      dplyr::summarise(
        mean_val = mean(.data[[val_col]], na.rm = TRUE),
        sd_val = stats::sd(.data[[val_col]], na.rm = TRUE),
        n_folds = dplyr::n(),
        .groups = "drop"
      )
    summ_path <- file.path(
      reports_dir,
      paste0("spatial_cv_", source, "_", sp_name, "_summary.csv")
    )
    utils::write.csv(summ, summ_path, row.names = FALSE)
    message("Wrote ", per_fold, " and ", summ_path)
  } else {
    message("Wrote ", per_fold)
  }

  spatial_cv_print_species_fold_validation(long, source, species)
  tryCatch(
    spatial_cv_append_variable_importance(
      bm.mod, source, species, reports_dir = reports_dir, console = TRUE
    ),
    error = function(e) {
      warning("Variable importance skip ", species, " (", source, "): ", conditionMessage(e))
    }
  )

  invisible(long)
}

spatial_cv_stack_layers <- function() {
  c("thetao", "tob", "nppv", "mlotst", "o2", "gebco_bathy", "gebco_slope")
}

spatial_cv_term_layer_weights <- function(term, stack_layers = spatial_cv_stack_layers()) {
  hits <- stack_layers[vapply(
    stack_layers,
    function(L) grepl(L, term, fixed = TRUE),
    logical(1L)
  )]
  if (!length(hits)) {
    return(stats::setNames(numeric(), character()))
  }
  w <- rep(1 / length(hits), length(hits))
  stats::setNames(w, hits)
}

spatial_cv_aggregate_term_importance <- function(terms, values, metric_name) {
  stack_layers <- spatial_cv_stack_layers()
  if (!length(terms)) {
    return(data.frame())
  }
  layer_sums <- stats::setNames(rep(0, length(stack_layers)), stack_layers)
  for (i in seq_along(terms)) {
    w <- spatial_cv_term_layer_weights(terms[i], stack_layers)
    if (!length(w)) next
    v <- abs(as.numeric(values[i]))
    for (nm in names(w)) {
      layer_sums[[nm]] <- layer_sums[[nm]] + v * w[nm]
    }
  }
  layer_sums <- layer_sums[layer_sums > 0]
  if (!length(layer_sums)) {
    return(data.frame())
  }
  data.frame(
    variable = names(layer_sums),
    value = 100 * as.numeric(layer_sums) / sum(layer_sums),
    importance_metric = metric_name,
    stringsAsFactors = FALSE
  )
}

spatial_cv_run_fold_from_name <- function(full.name) {
  m <- regexpr("RUN([0-9]+)", full.name, perl = TRUE)
  if (m[1L] == -1L) return(NA_integer_)
  as.integer(substr(full.name, m[1L] + 3L, m[1L] + attr(m, "match.length") - 1L))
}

spatial_cv_maxnet_layer_importance <- function(maxnet_obj) {
  fit <- tryCatch(biomod2::get_formal_model(maxnet_obj), error = function(e) NULL)
  if (is.null(fit) || is.null(fit$betas) || !length(fit$betas)) {
    return(data.frame())
  }
  spatial_cv_aggregate_term_importance(names(fit$betas), fit$betas, "maxnet_abs_beta_sum_pct")
}

spatial_cv_glm_layer_importance <- function(glm_obj) {
  fit <- tryCatch(biomod2::get_formal_model(glm_obj), error = function(e) NULL)
  if (is.null(fit)) return(data.frame())
  cf <- tryCatch(summary(fit)$coefficients, error = function(e) NULL)
  if (is.null(cf) || !nrow(cf)) {
    cf <- tryCatch(coef(summary(fit)), error = function(e) NULL)
  }
  if (is.null(cf) || !nrow(cf)) return(data.frame())
  rn <- rownames(cf)
  env_rows <- which(!grepl("^\\(Intercept\\)$", rn))
  if (!length(env_rows)) return(data.frame())
  spatial_cv_aggregate_term_importance(rn[env_rows], cf[env_rows, 1L], "glm_abs_coef_sum_pct")
}

spatial_cv_vi_from_biomod <- function(bm, model_pat) {
  vi <- tryCatch(
    as.data.frame(biomod2::get_variables_importance(bm)),
    error = function(e) data.frame()
  )
  if (!nrow(vi)) return(vi)
  vi <- vi[vi$rand == 1L & grepl(model_pat, vi$full.name), , drop = FALSE]
  if (!nrow(vi)) return(vi)
  vi$fold <- vapply(vi$full.name, spatial_cv_run_fold_from_name, integer(1L))
  vi$importance_metric <- "biomod2_var_imp"
  vi$value <- vi$var.imp
  vi$variable <- vi$expl.var
  vi
}

spatial_cv_load_single_model <- function(sp_id, mid, mn) {
  run_dir <- project_path("outputs/models", sp_id, mid)
  fpath <- file.path(run_dir, sp_id, "models", mid, mn)
  if (!file.exists(fpath)) return(NULL)
  env <- new.env(parent = emptyenv())
  load(fpath, envir = env)
  get(mn, envir = env)
}

spatial_cv_variable_importance_one <- function(bm.mod, source, species, sp_name, modeling.id) {
  presence_only <- identical(source, "gbif")
  configs_alg <- spatial_cv_models(presence_only)
  rows <- list()
  for (alg in configs_alg) {
    pat <- paste0("_", alg, "$")
    vi <- spatial_cv_vi_from_biomod(bm.mod, pat)
    if (nrow(vi)) {
      for (i in seq_len(nrow(vi))) {
        rows[[length(rows) + 1L]] <- data.frame(
          source = source,
          species = species,
          model = alg,
          variable = vi$variable[i],
          importance_metric = vi$importance_metric[i],
          value = vi$value[i],
          fold = ifelse(is.na(vi$fold[i]), "pooled", as.character(vi$fold[i])),
          stringsAsFactors = FALSE
        )
      }
    }
    model_names <- biomod2::get_built_models(bm.mod)
    model_names <- model_names[grepl(pat, model_names)]
    for (mn in model_names) {
      fold <- spatial_cv_run_fold_from_name(mn)
      fold_lab <- ifelse(is.na(fold), "pooled", as.character(fold))
      obj <- spatial_cv_load_single_model(sp_name, modeling.id, mn)
      if (is.null(obj)) next
      tab <- if (alg == "MAXNET") {
        spatial_cv_maxnet_layer_importance(obj)
      } else if (alg == "GLM") {
        spatial_cv_glm_layer_importance(obj)
      } else {
        data.frame()
      }
      if (!nrow(tab)) next
      for (j in seq_len(nrow(tab))) {
        rows[[length(rows) + 1L]] <- data.frame(
          source = source,
          species = species,
          model = alg,
          variable = tab$variable[j],
          importance_metric = tab$importance_metric[j],
          value = tab$value[j],
          fold = fold_lab,
          stringsAsFactors = FALSE
        )
      }
    }
  }
  if (!length(rows)) return(data.frame())
  out <- do.call(rbind, rows)
  out <- out[out$variable %in% spatial_cv_stack_layers(), , drop = FALSE]
  out
}

spatial_cv_append_variable_importance <- function(
    bm.mod,
    source,
    species,
    reports_dir = project_path("outputs/reports"),
    console = FALSE
) {
  sp_name <- gsub(" ", ".", species)
  mid <- paste0("spatial_cv_", source)
  chunk <- spatial_cv_variable_importance_one(bm.mod, source, species, sp_name, mid)
  if (!nrow(chunk)) {
    return(invisible(NULL))
  }
  out_path <- file.path(reports_dir, "spatial_cv_variable_importance.csv")
  existing <- if (file.exists(out_path)) {
    utils::read.csv(out_path, stringsAsFactors = FALSE)
  } else {
    data.frame()
  }
  key <- function(d) paste(d$source, d$species, sep = "|")
  if (nrow(existing)) {
    existing <- existing[!key(existing) %in% key(chunk), , drop = FALSE]
  }
  out <- rbind(existing, chunk)
  out <- out[order(out$source, out$species, out$model, out$fold, out$variable), ]
  fold_rows <- out[!is.na(suppressWarnings(as.integer(out$fold))), , drop = FALSE]
  out <- out[out$fold != "mean_across_folds", , drop = FALSE]
  if (nrow(fold_rows)) {
    if (!requireNamespace("dplyr", quietly = TRUE)) {
      utils::install.packages("dplyr", repos = "https://cloud.r-project.org")
    }
    suppressPackageStartupMessages(library(dplyr))
    pooled <- fold_rows %>%
      dplyr::group_by(.data$source, .data$species, .data$model, .data$variable, .data$importance_metric) %>%
      dplyr::summarise(value = mean(.data$value, na.rm = TRUE), .groups = "drop")
    pooled$fold <- "mean_across_folds"
    out <- rbind(out, as.data.frame(pooled))
  }
  utils::write.csv(out, out_path, row.names = FALSE)
  message("Updated variable importance (", nrow(chunk), " rows) -> ", out_path)
  if (isTRUE(console) && nrow(chunk)) {
    vi_show <- out[out$source == source & out$species == species & out$fold == "mean_across_folds", , drop = FALSE]
    spatial_cv_print_variable_importance_top(
      vi_show,
      title = paste0("Variable importance (mean across folds) | ", source, " | ", species)
    )
  }
  invisible(out)
}

#' Rebuild variable-importance CSV from all saved spatial_cv_* model outputs.
spatial_cv_export_all_variable_importance <- function(
    species = DATASET_SPECIES,
    reports_dir = project_path("outputs/reports")
) {
  species_ids <- vapply(species, function(s) gsub(" ", ".", s), character(1L))
  species_map <- setNames(species, species_ids)
  configs <- list(
    list(source = "gbif", mid = "spatial_cv_gbif"),
    list(source = "medits", mid = "spatial_cv_medits"),
    list(source = "obis", mid = "spatial_cv_obis")
  )
  out_path <- file.path(reports_dir, "spatial_cv_variable_importance.csv")
  if (file.exists(out_path)) {
    file.remove(out_path)
  }
  owd_top <- getwd()
  on.exit(setwd(owd_top), add = TRUE)
  for (cfg in configs) {
    for (sp_id in species_ids) {
      run_dir <- project_path("outputs/models", sp_id, cfg$mid)
      obj_file <- file.path(run_dir, sp_id, paste0(sp_id, ".", cfg$mid, ".models.out"))
      if (!file.exists(obj_file)) next
      setwd(run_dir)
      bm <- get(load(file.path(sp_id, paste0(sp_id, ".", cfg$mid, ".models.out"))))
      spatial_cv_append_variable_importance(
        bm,
        cfg$source,
        species_map[[sp_id]],
        reports_dir = reports_dir,
        console = FALSE
      )
    }
  }
  if (file.exists(out_path)) {
    spatial_cv_print_variable_importance_top(
      utils::read.csv(out_path, stringsAsFactors = FALSE),
      title = "Spatial CV top predictors (mean across folds, all species)"
    )
  }
  invisible(out_path)
}