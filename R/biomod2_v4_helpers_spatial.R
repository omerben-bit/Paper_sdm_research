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
    species,
    folds_path = project_path("data/processed/spatial_cv_folds_gbif.csv")
) {
  if (!requireNamespace("arrow", quietly = TRUE)) {
    utils::install.packages("arrow", repos = "https://cloud.r-project.org")
  }
  gbif_paths <- list.files(project_path(RAW_GBIF_DIR), pattern = "\\.parquet$", full.names = TRUE)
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
  df <- dplyr::bind_rows(lapply(gbif_paths, read_one)) %>%
    dplyr::filter(.data$scientificName == species) %>%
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
      scientificName = species,
      x = .data$decimalLongitude,
      y = .data$decimalLatitude
    )

  pts <- join_spatial_folds(pts, folds_path) %>%
    dplyr::filter(!is.na(.data$fold_id))

  if (nrow(pts) < MIN_RECORDS) {
    stop("Too few GBIF presences with folds for ", species, ": ", nrow(pts), call. = FALSE)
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

biomod2_format_pa_data <- function(pa, env, sp_name) {
  env <- sdm_filter_expl_var(env)
  biomod2::BIOMOD_FormatingData(
    resp.var = as.integer(pa$presence),
    expl.var = env,
    resp.xy = pa[, c("x", "y")],
    resp.name = sp_name,
    filter.raster = TRUE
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
  pa_col <- grep("^PA", names(sd), value = TRUE)[1L]
  if (is.na(pa_col)) pa_col <- "PA1"

  pts <- pts_with_folds %>%
    dplyr::mutate(.join_key = spatial_cv_join_key(x, y))
  sd$.join_key <- spatial_cv_join_key(sd$x, sd$y)

  fold_lookup <- pts %>%
    dplyr::group_by(.join_key) %>%
    dplyr::slice(1) %>%
    dplyr::ungroup() %>%
    dplyr::select(.join_key, fold_id)

  fold_id <- rep(NA_integer_, nrow(sd))
  m <- match(sd$.join_key, fold_lookup$.join_key)
  fold_id[!is.na(m)] <- fold_lookup$fold_id[m[!is.na(m)]]

  abs_idx <- which(sd[[resp_col]] == 0)
  if (length(abs_idx) && any(is.na(fold_id[abs_idx])) && !is.null(blocks_geojson)) {
    fold_id[abs_idx] <- assign_fold_from_blocks(
      sd$x[abs_idx], sd$y[abs_idx], blocks_geojson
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
  if (isTRUE(presence_only)) c("BOYCE", "ROC") else c("TSS", "ROC")
}

spatial_cv_models <- function(presence_only) {
  if (isTRUE(presence_only)) c("MAXNET") else c("GLM", "MAXNET")
}

biomod2_run_spatial_cv <- function(
    bm.format,
    pts_with_folds,
    modeling.id,
    presence_only = TRUE,
    k = SPATIAL_CV_K,
    var.import = 0L,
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

  invisible(long)
}