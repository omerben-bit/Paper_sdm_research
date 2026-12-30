# Regenerate spatial-cv-sdm-summary.html (interactive dataset × species UI).
# Run from PROJECT_ROOT: Rscript outputs/reports/_build_summary_html.R

source("R/config.R")
setwd(PROJECT_ROOT)
`%||%` <- function(a, b) if (is.null(a)) b else a

suppressPackageStartupMessages({
  library(jsonlite)
})

source("R/biomod2_v4_helpers_spatial.R")
source("R/medits_pa_builder.R")
source("R/obis_pa_builder.R")
source("R/israel_trawl_pa_builder.R")

reports_dir <- "outputs/reports"
media_dir <- file.path(reports_dir, "media")
dir.create(media_dir, recursive = TRUE, showWarnings = FALSE)

store_root <- Sys.getenv(
  "SPATIAL_CV_STORE_ROOT",
  unset = "C:/Users/omerb/AppData/Local/Cursor/AgentStores/cursor_agent_stores/bc-90874986-9bef-494a-b3e6-b5cc1b9c7cc0/files"
)
store_docs <- file.path(store_root, "docs")
store_media <- file.path(store_root, "media")
dir.create(store_docs, recursive = TRUE, showWarnings = FALSE)
dir.create(store_media, recursive = TRUE, showWarnings = FALSE)

run_ts <- if (file.exists(file.path(reports_dir, "spatial_cv_sdm_run.log"))) {
  format(file.info(file.path(reports_dir, "spatial_cv_sdm_run.log"))$mtime, "%Y-%m-%d %H:%M Asia/Jerusalem")
} else {
  format(Sys.time(), "%Y-%m-%d %H:%M Asia/Jerusalem")
}

build_env_predictor_correlation <- function() {
  suppressPackageStartupMessages(library(terra))
  env <- load_sdm_env_stack(bbox = STUDY_BBOX)
  n_samp <- min(25000L, max(5000L, terra::ncell(env)))
  set.seed(42L)
  samp <- terra::spatSample(env, size = n_samp, method = "random", df = TRUE, na.rm = TRUE)
  vars <- intersect(SDM_PREDICTOR_LAYERS, names(samp))
  mat <- as.matrix(samp[, vars, drop = FALSE])
  cor_mat <- stats::cor(mat, use = "pairwise.complete.obs")
  cor_csv <- file.path(reports_dir, "env_predictor_correlation.csv")
  utils::write.csv(round(cor_mat, 4), cor_csv)

  png_paths <- c(
    file.path(media_dir, "env_predictor_correlation.png"),
    file.path(store_media, "env_predictor_correlation.png")
  )
  n <- nrow(cor_mat)
  pal <- grDevices::colorRampPalette(c("#2166ac", "#f7f7f7", "#b2182b"))(101)
  png(png_paths[1], width = 720, height = 640, res = 120)
  on.exit(grDevices::dev.off(), add = TRUE)
  par(mar = c(8, 8, 3, 6))
  graphics::image(
    1:n, 1:n, t(cor_mat[n:1, , drop = FALSE]),
    col = pal, zlim = c(-1, 1),
    axes = FALSE, xlab = "", ylab = "",
    main = paste0("Pearson r — Mediterranean bbox (n=", nrow(mat), " cells)")
  )
  graphics::axis(1, at = seq_len(n), labels = vars, las = 2, cex.axis = 0.75)
  graphics::axis(2, at = seq_len(n), labels = rev(vars), las = 2, cex.axis = 0.75)
  for (i in seq_len(n)) {
    for (j in seq_len(n)) {
      graphics::text(i, j, sprintf("%.2f", cor_mat[i, j]), cex = 0.65)
    }
  }
  legend_vals <- seq(-1, 1, length.out = 5)
  graphics::par(xpd = NA)
  graphics::legend(
    x = n + 0.65, y = n / 2,
    legend = sprintf("%.1f", legend_vals), fill = pal[seq(1, 101, length.out = 5)],
    title = "r", bty = "n", cex = 0.7
  )
  for (dest in png_paths[-1]) {
    file.copy(png_paths[1], dest, overwrite = TRUE)
  }
  list(
    variables = vars,
    n_cells = nrow(mat),
    cor = round(cor_mat, 3)
  )
}

env_cor <- tryCatch(build_env_predictor_correlation(), error = function(e) {
  message("env predictor correlation skipped: ", conditionMessage(e))
  NULL
})

sp_slug <- function(sp) gsub(" ", ".", sp)

safe_counts <- function(expr) {
  tryCatch(expr, error = function(e) list(error = conditionMessage(e)))
}

gbif_counts <- function(sp) {
  if (!file.exists(project_path("data/processed/spatial_cv_folds_gbif.csv"))) {
    return(list(available = FALSE))
  }
  gbif_err <- NULL
  pres <- tryCatch(
    load_gbif_presence_folds(sp),
    error = function(e) {
      gbif_err <<- conditionMessage(e)
      NULL
    }
  )
  if (is.null(pres) || !nrow(pres)) {
    return(list(
      available = FALSE,
      presences = 0L,
      pseudo_bg = NA_integer_,
      skip_reason = gbif_err %||% "No GBIF presences with folds"
    ))
  }
  n_pres <- nrow(pres)
  list(available = TRUE, presences = n_pres, pseudo_bg = as.integer(SDM_BACKGROUND_POINTS))
}

medits_counts <- function(sp) {
  medits_err <- NULL
  pa <- tryCatch(
    build_medits_pa_table(sp),
    error = function(e) {
      medits_err <<- conditionMessage(e)
      NULL
    }
  )
  if (is.null(pa) || !nrow(pa)) {
    return(list(available = FALSE, skip_reason = medits_err %||% "No MEDITS PA rows"))
  }
  n_pres <- sum(pa$presence == 1L)
  list(
    available = n_pres >= MIN_RECORDS,
    presences = n_pres,
    absences = sum(pa$presence == 0L),
    total = nrow(pa),
    skip_reason = if (n_pres < MIN_RECORDS) {
      paste0("presences=", n_pres, " < MIN_RECORDS=", MIN_RECORDS)
    } else {
      NA_character_
    }
  )
}

israel_trawl_counts <- function(sp, source) {
  cancel <- "folds cancelled because the sample is too small"
  pa <- tryCatch(
    build_israel_trawl_pa_table(sp, source = source, assign_folds = FALSE),
    error = function(e) e
  )
  if (inherits(pa, "error") || is.null(pa) || !nrow(pa)) {
    skip <- if (inherits(pa, "error")) conditionMessage(pa) else "No PA rows after coordinate join"
    return(list(available = FALSE, skip_reason = paste0(cancel, "; ", skip)))
  }
  n_pres <- sum(pa$presence == 1L)
  n_abs <- sum(pa$presence == 0L)
  fit_path <- file.path(reports_dir, "israel_full_sample_fit_summary.csv")
  fitted <- FALSE
  skip <- NA_character_
  if (file.exists(fit_path)) {
    fit <- read.csv(fit_path, stringsAsFactors = FALSE)
    hit <- fit[fit$species == sp & fit$source == source, , drop = FALSE]
    if (nrow(hit) && identical(as.character(hit$status[1]), "fitted")) {
      fitted <- TRUE
    } else if (nrow(hit) && !is.na(hit$skip_reason[1]) && nzchar(as.character(hit$skip_reason[1]))) {
      skip <- paste0(cancel, "; ", as.character(hit$skip_reason[1]))
    }
  }
  if (!fitted && (is.na(skip) || !nzchar(skip))) {
    skip <- if (n_pres < MIN_RECORDS) {
      paste0(cancel, "; presences=", n_pres, " < MIN_RECORDS=", MIN_RECORDS)
    } else {
      paste0(cancel, "; full-sample fit not recorded")
    }
  }
  list(
    available = fitted,
    presences = n_pres,
    absences = n_abs,
    total = nrow(pa),
    skip_reason = if (fitted) paste0(cancel, "; full-sample fit; fold TSS/ROC not reported") else skip
  )
}

obis_counts <- function(sp) {
  path <- file.path(RAW_OBIS_DIR, paste0(gsub(" ", "_", sp), "_pa.parquet"))
  if (!file.exists(project_path(path))) {
    return(list(available = FALSE))
  }
  raw <- tryCatch(load_obis_pa_raw(sp), error = function(e) NULL)
  if (is.null(raw)) {
    return(list(available = FALSE))
  }
  pa <- tryCatch(build_obis_pa_table(sp), error = function(e) NULL)
  n_abs <- sum(raw$presence == 0L)
  n_pres <- sum(raw$presence == 1L)
  skip <- NA_character_
  if (is.null(pa) || !nrow(pa)) {
    skip <- if (n_abs < OBIS_MIN_ABSENCES) {
      paste0(
        "OBIS PA skip ", sp, ": absences=", n_abs,
        " < OBIS_MIN_ABSENCES=", OBIS_MIN_ABSENCES, " (no PO fallback)"
      )
    } else if (n_pres < MIN_RECORDS) {
      paste0("presences=", n_pres, " < MIN_RECORDS=", MIN_RECORDS)
    } else {
      "OBIS PA table empty after fold assignment"
    }
  }
  list(
    available = !is.null(pa) && nrow(pa) > 0,
    raw_presences = n_pres,
    raw_absences = n_abs,
    modeled_presences = if (!is.null(pa)) sum(pa$presence == 1L) else NA_integer_,
    modeled_absences = if (!is.null(pa)) sum(pa$presence == 0L) else NA_integer_,
    obis_cv_ok = !is.null(pa) && nrow(pa) > 0,
    skip_reason = skip
  )
}

detect_algos <- function(source) {
  path <- file.path(reports_dir, sprintf("spatial_cv_%s_all_species.csv", source))
  if (!file.exists(path)) return(character())
  unique(read.csv(path, stringsAsFactors = FALSE)$algo)
}

gbif_algos <- detect_algos("gbif")
med_algos <- detect_algos("medits")
obis_algos <- detect_algos("obis")
israel_day_algos <- detect_algos("israel_trawl_day")
israel_night_algos <- detect_algos("israel_trawl_night")

# Full pipeline lists when SPATIAL_CV_EXTRA_MODELS=TRUE (see spatial_cv_models()).
gbif_comparison_algos <- c("MAXNET", "RF", "GAM", "KUMO")
pa_comparison_algos <- c("GLM", "MAXNET", "RF", "XGBOOST", "GAM", "KUMO")
gbif_algo_order <- c(gbif_comparison_algos, setdiff(gbif_algos, gbif_comparison_algos))
med_algo_order <- c(pa_comparison_algos, setdiff(med_algos, pa_comparison_algos))
obis_algo_order <- c(pa_comparison_algos, setdiff(obis_algos, pa_comparison_algos))
israel_algo_order <- c(pa_comparison_algos, setdiff(israel_day_algos, pa_comparison_algos))

order_algos <- function(have, template) {
  x <- template[template %in% have]
  if (!length(x) && length(have)) x <- sort(have)
  x
}
gbif_algos <- order_algos(gbif_algos, gbif_algo_order)
med_algos <- order_algos(med_algos, med_algo_order)
obis_algos <- order_algos(obis_algos, obis_algo_order)
israel_day_algos <- order_algos(israel_day_algos, israel_algo_order)
israel_night_algos <- order_algos(israel_night_algos, israel_algo_order)

fold_block <- function(path, cols) {
  if (!file.exists(path)) return(NULL)
  d <- read.csv(path, stringsAsFactors = FALSE)
  d$validation <- suppressWarnings(as.numeric(d$validation))
  d <- d[!is.na(d$validation), ]
  d$fold <- as.integer(sub("RUN", "", d$run))
  rows <- list()
  for (f in 1:5) {
    row <- list(fold = f)
    for (col in cols) {
      algo <- col[[1]]
      met <- col[[2]]
      hit <- d[d$fold == f & d$algo == algo & d$metric.eval == met, ]
      row[[paste(algo, met, sep = "_")]] <- if (nrow(hit)) round(hit$validation[1], 3) else NA_real_
    }
    rows[[length(rows) + 1]] <- row
  }
  mean_row <- list(fold = "Mean")
  for (col in cols) {
    algo <- col[[1]]
    met <- col[[2]]
    vals <- d[d$algo == algo & d$metric.eval == met, "validation"]
    mean_row[[paste(algo, met, sep = "_")]] <- if (length(vals)) round(mean(vals), 3) else NA_real_
  }
  rows[[length(rows) + 1]] <- mean_row
  list(columns = vapply(cols, function(c) paste(c[[1]], c[[2]]), character(1)), rows = rows)
}

metric_cols <- function(algos, metrics) {
  out <- list()
  for (a in algos) {
    for (m in metrics) {
      out[[length(out) + 1]] <- list(a, m)
    }
  }
  out
}

model_comparison_block <- function(path, algos, primary_metric, secondary_metric) {
  if (!length(algos) || !file.exists(path)) {
    return(NULL)
  }
  d <- read.csv(path, stringsAsFactors = FALSE)
  d$validation <- suppressWarnings(as.numeric(d$validation))
  d <- d[!is.na(d$validation), ]
  if (!nrow(d)) {
    return(NULL)
  }
  rows <- lapply(algos, function(algo) {
    pri <- d[d$algo == algo & d$metric.eval == primary_metric, "validation", drop = TRUE]
    sec <- d[d$algo == algo & d$metric.eval == secondary_metric, "validation", drop = TRUE]
    list(
      algo = algo,
      primary = if (length(pri)) round(mean(pri), 3) else NA_real_,
      secondary = if (length(sec)) round(mean(sec), 3) else NA_real_
    )
  })
  list(
    primary_metric = primary_metric,
    secondary_metric = secondary_metric,
    rows = rows
  )
}

gbif_cols <- metric_cols(gbif_algos, c("BOYCE", "ROC"))
med_cols <- metric_cols(med_algos, c("TSS", "ROC"))
obis_cols <- metric_cols(obis_algos, c("TSS", "ROC"))
israel_day_cols <- metric_cols(israel_day_algos, c("TSS", "ROC"))
israel_night_cols <- metric_cols(israel_night_algos, c("TSS", "ROC"))

vi_path <- file.path(reports_dir, "spatial_cv_variable_importance.csv")
vi <- if (file.exists(vi_path)) read.csv(vi_path, stringsAsFactors = FALSE) else data.frame()

kumo_winner_path <- file.path(reports_dir, "kumo_spatial_cv_winner_summary.csv")
kumo_winners <- if (file.exists(kumo_winner_path)) {
  read.csv(kumo_winner_path, stringsAsFactors = FALSE)
} else {
  data.frame()
}

vi_for <- function(source, species, model = NULL) {
  if (!nrow(vi)) return(list())
  use_kumo <- nrow(kumo_winners) > 0 &&
    any(
      kumo_winners$source == source &
        kumo_winners$species == species &
        kumo_winners$used_kumo_for_map == "yes"
    )
  metric <- if (use_kumo) "kumo_perm_imp" else "biomod2_var_imp"
  p <- vi[vi$fold == "mean_across_folds" & vi$importance_metric == metric, ]
  p <- p[p$source == source & p$species == species, ]
  if (!is.null(model) && nzchar(model)) {
    p <- p[p$model == model, ]
  }
  p <- p[order(-p$value), ]
  if (!nrow(p)) return(list())
  lapply(seq_len(nrow(p)), function(i) {
    list(variable = p$variable[i], value = round(p$value[i], 4), model = p$model[i])
  })
}

species_meta <- lapply(DATASET_SPECIES, function(sp) {
  list(
    name = sp,
    slug = sp_slug(sp),
    habitat = unname(STUDY_SPECIES_HABITAT[[sp]])
  )
})

sources <- list(
  gbif = list(
    label = "GBIF",
    kind = "PO",
    fold_map = "media/spatial_cv_folds_gbif.png",
    metrics = "BOYCE, ROC",
    primary_metric = "BOYCE",
    secondary_metric = "ROC",
    comparison_algos = gbif_comparison_algos,
    default_algos = gbif_algos
  ),
  medits = list(
    label = "MEDITS",
    kind = "PA",
    fold_map = "media/spatial_cv_folds_medits.png",
    metrics = "TSS, ROC",
    primary_metric = "TSS",
    secondary_metric = "ROC",
    comparison_algos = pa_comparison_algos,
    default_algos = med_algos
  ),
  obis = list(
    label = "OBIS",
    kind = "PA (documented absences)",
    fold_map = "media/spatial_cv_folds_obis.png",
    metrics = "TSS, ROC",
    primary_metric = "TSS",
    secondary_metric = "ROC",
    comparison_algos = pa_comparison_algos,
    default_algos = obis_algos
  ),
  israel_trawl_day = list(
    label = unname(ISRAEL_TRAWL_SOURCE_LABELS[["israel_trawl_day"]]),
    kind = "PA (haul counts)",
    fold_map = "",
    metrics = "none (folds cancelled)",
    primary_metric = "TSS",
    secondary_metric = "ROC",
    comparison_algos = pa_comparison_algos,
    default_algos = israel_day_algos
  ),
  israel_trawl_night = list(
    label = unname(ISRAEL_TRAWL_SOURCE_LABELS[["israel_trawl_night"]]),
    kind = "PA (haul counts)",
    fold_map = "",
    metrics = "none (folds cancelled)",
    primary_metric = "TSS",
    secondary_metric = "ROC",
    comparison_algos = pa_comparison_algos,
    default_algos = israel_night_algos
  )
)

data_bundle <- list(
  updated = run_ts,
  species = species_meta,
  sources = sources,
  counts = list(),
  validation = list(),
  model_comparison = list(),
  variable_importance = list(),
  spatial_cv_maps = list(),
  kumo_spatial_cv_winners = if (nrow(kumo_winners)) {
    lapply(seq_len(nrow(kumo_winners)), function(i) as.list(kumo_winners[i, , drop = FALSE]))
  } else {
    list()
  },
  env_correlation = if (!is.null(env_cor)) {
    list(
      n_cells = env_cor$n_cells,
      variables = env_cor$variables,
      matrix = lapply(seq_len(nrow(env_cor$cor)), function(i) {
        as.list(as.numeric(env_cor$cor[i, ]))
      })
    )
  } else {
    NULL
  }
)

comparison_csv <- data.frame(
  source = character(),
  species = character(),
  algo = character(),
  primary_metric = character(),
  mean_primary = numeric(),
  secondary_metric = character(),
  mean_secondary = numeric(),
  stringsAsFactors = FALSE
)

for (sp in DATASET_SPECIES) {
  sid <- sp_slug(sp)
  data_bundle$counts[[sp]] <- list(
    gbif = gbif_counts(sp),
    medits = medits_counts(sp),
    obis = obis_counts(sp),
    israel_trawl_day = israel_trawl_counts(sp, "israel_trawl_day"),
    israel_trawl_night = israel_trawl_counts(sp, "israel_trawl_night")
  )
  for (src in names(sources)) {
    path <- file.path(reports_dir, sprintf("spatial_cv_%s_%s_per_fold.csv", src, sid))
    cols <- switch(
      src,
      gbif = gbif_cols,
      medits = med_cols,
      obis = obis_cols,
      israel_trawl_day = israel_day_cols,
      israel_trawl_night = israel_night_cols
    )
    key <- paste(src, sp, sep = "|")
    israel_src <- src %in% c("israel_trawl_day", "israel_trawl_night")
    data_bundle$validation[[key]] <- if (israel_src) NULL else fold_block(path, cols)
    info <- sources[[src]]
    cmp <- if (israel_src) {
      NULL
    } else {
      model_comparison_block(
        path,
        info$comparison_algos,
        info$primary_metric,
        info$secondary_metric
      )
    }
    data_bundle$model_comparison[[key]] <- cmp
    if (!is.null(cmp)) {
      for (row in cmp$rows) {
        comparison_csv <- rbind(
          comparison_csv,
          data.frame(
            source = src,
            species = sp,
            algo = row$algo,
            primary_metric = cmp$primary_metric,
            mean_primary = row$primary,
            secondary_metric = cmp$secondary_metric,
            mean_secondary = row$secondary,
            stringsAsFactors = FALSE
          )
        )
      }
    }
    data_bundle$variable_importance[[key]] <- vi_for(src, sp)
    map_rel <- sprintf("media/spatial_cv_%s_%s_kumo_suitability.png", src, sid)
    map_full <- file.path(reports_dir, map_rel)
    data_bundle$spatial_cv_maps[[key]] <- if (file.exists(map_full)) map_rel else NA_character_
  }
}

attempt_log_path <- file.path(reports_dir, "new_species_attempt_log.csv")
if (file.exists(attempt_log_path)) {
  att <- read.csv(attempt_log_path, stringsAsFactors = FALSE)
  for (i in seq_len(nrow(att))) {
    if (!identical(as.character(att$status[i]), "skipped")) next
    sp <- as.character(att$species[i])
    src <- as.character(att$source[i])
    if (identical(src, "combined_med")) next
    if (is.null(data_bundle$counts[[sp]]) || is.null(data_bundle$counts[[sp]][[src]])) next
    sid <- gsub(" ", ".", sp, fixed = TRUE)
    per_fold <- file.path(reports_dir, sprintf("spatial_cv_%s_%s_per_fold.csv", src, sid))
    if (file.exists(per_fold)) next
    data_bundle$counts[[sp]][[src]]$skip_reason <- as.character(att$reason[i])
    data_bundle$counts[[sp]][[src]]$available <- FALSE
  }
}

partial_path <- file.path(reports_dir, "partial_run_reasons.csv")
if (file.exists(partial_path)) {
  pr <- read.csv(partial_path, stringsAsFactors = FALSE)
  for (i in seq_len(nrow(pr))) {
    st <- as.character(pr$status[i])
    sp <- as.character(pr$species[i])
    src <- as.character(pr$source[i])
    israel_src <- src %in% c("israel_trawl_day", "israel_trawl_night")
    if (!israel_src && !st %in% c("skipped", "partial")) next
    reason <- as.character(pr$reason[i])
    if (identical(src, "combined_med")) next
    if (is.null(data_bundle$counts[[sp]]) || is.null(data_bundle$counts[[sp]][[src]])) next
    data_bundle$counts[[sp]][[src]]$skip_reason <- reason
    if (identical(st, "skipped")) {
      data_bundle$counts[[sp]][[src]]$available <- FALSE
    }
  }
}

cmp_csv_path <- file.path(reports_dir, "model_comparison_summary.csv")
utils::write.csv(comparison_csv, cmp_csv_path, row.names = FALSE)
message("Wrote ", cmp_csv_path, " (", nrow(comparison_csv), " rows)")

combined_summary_path <- file.path(reports_dir, "combined_med_fit_summary.csv")
combined_vi_path <- file.path(reports_dir, "combined_med_variable_importance.csv")
combined_fit <- if (file.exists(combined_summary_path)) {
  read.csv(combined_summary_path, stringsAsFactors = FALSE)
} else {
  data.frame()
}
combined_vi <- if (file.exists(combined_vi_path)) {
  read.csv(combined_vi_path, stringsAsFactors = FALSE)
} else {
  data.frame()
}
combined_med_bundle <- list()
for (sp in DATASET_SPECIES) {
  sid <- sp_slug(sp)
  row <- if (nrow(combined_fit)) combined_fit[combined_fit$species == sp, , drop = FALSE] else data.frame()
  vi_sp <- if (nrow(combined_vi)) {
    v <- combined_vi[combined_vi$species == sp, , drop = FALSE]
    if (nrow(v)) {
      v <- v[order(-v$value), ]
      lapply(seq_len(nrow(v)), function(i) {
        list(
          variable = v$variable[i],
          value = round(v$value[i], 4),
          model = v$model_metric[i]
        )
      })
    } else {
      list()
    }
  } else {
    list()
  }
  map_png <- sprintf("media/combined_med_%s_suitability.png", sid)
  vi_png <- sprintf("media/combined_med_%s_var_importance.png", sid)
  combined_med_bundle[[sp]] <- list(
    status = if (nrow(row)) row$status[1] else "not_run",
    mode = if (nrow(row) && nzchar(row$mode[1])) row$mode[1] else NA,
    algorithms = if (nrow(row)) row$algorithms[1] else NA,
    n_presences = if (nrow(row)) row$n_presences[1] else NA,
    n_absences = if (nrow(row)) row$n_absences[1] else NA,
    skip_reason = if (nrow(row)) row$skip_reason[1] else "Run R/run_combined_med_sdm.R",
    map_png = if (file.exists(file.path(reports_dir, map_png))) map_png else NA,
    vi_png = if (file.exists(file.path(reports_dir, vi_png))) vi_png else NA,
    variable_importance = vi_sp
  )
}
data_bundle$combined_med <- combined_med_bundle
if (file.exists(partial_path)) {
  pr <- read.csv(partial_path, stringsAsFactors = FALSE)
  for (i in seq_len(nrow(pr))) {
    if (!identical(as.character(pr$source[i]), "combined_med")) next
    if (!as.character(pr$status[i]) %in% c("skipped", "partial")) next
    sp <- as.character(pr$species[i])
    if (is.null(data_bundle$combined_med[[sp]])) next
    data_bundle$combined_med[[sp]]$skip_reason <- as.character(pr$reason[i])
  }
}

biooracle_summary_path <- file.path(reports_dir, "biooracle_2100_change_summary.csv")
rel_under_reports <- function(abs_path) {
  if (is.null(abs_path) || is.na(abs_path) || !nzchar(abs_path) || !file.exists(abs_path)) {
    return(NA_character_)
  }
  p <- normalizePath(abs_path, winslash = "/", mustWork = TRUE)
  base <- normalizePath(reports_dir, winslash = "/", mustWork = TRUE)
  sub(paste0("^", base, "/?"), "", p)
}
biooracle_bundle <- list(
  scenarios = list(
    central = list(
      slug = "central",
      label = "Central — RCP4.5 (~SSP2-4.5)",
      rcp = "RCP45"
    ),
    optimistic = list(
      slug = "optimistic",
      label = "Optimistic — RCP2.6",
      rcp = "RCP26"
    ),
    pessimistic = list(
      slug = "pessimistic",
      label = "Pessimistic — RCP8.5",
      rcp = "RCP85"
    )
  ),
  note = paste(
    "Bio-ORACLE 2.2 (BO22) 2100 mean temperature replaces CMEMS thetao/tob;",
    "nppv, o2, mlotst, bathymetry unchanged from current sdm_env_stack.tif.",
    "Current map: combined Med ensemble on present-day stack (§5); 2100 map: same ensemble re-projected on scenario stack."
  ),
  maps = list()
)
current_suitability_png <- function(species) {
  sid <- sp_slug(species)
  rel <- sprintf("media/combined_med_%s_suitability.png", sid)
  if (file.exists(file.path(reports_dir, rel))) {
    return(rel)
  }
  NA_character_
}
if (file.exists(biooracle_summary_path)) {
  bo_df <- read.csv(biooracle_summary_path, stringsAsFactors = FALSE)
  for (i in seq_len(nrow(bo_df))) {
    row <- bo_df[i, ]
    key <- paste(row$species, row$scenario_slug, sep = "|")
    biooracle_bundle$maps[[key]] <- list(
      species = row$species,
      scenario_slug = row$scenario_slug,
      scenario_label = row$scenario_label,
      current_png = current_suitability_png(row$species),
      future_png = rel_under_reports(row$future_png),
      delta_png = rel_under_reports(row$delta_png),
      pct_png = rel_under_reports(row$pct_png)
    )
  }
}
data_bundle$biooracle_2100 <- biooracle_bundle

kumo_metrics_path <- file.path(reports_dir, "kumo_tabular_all_species_metrics.json")
kumo_bundle <- list(
  note = paste(
    "NVIDIA KumoTabular (size=small, CPU) on exported combined Med PA + env.",
    "Stratified train/test split matches R/export_combined_med_pa_tabular.R;",
    "context capped at 1500 train rows; holdout metrics only (no Med-wide projection).",
    "GLM column: sklearn logistic regression on full train split."
  ),
  rows = list()
)
if (file.exists(kumo_metrics_path)) {
  kumo_raw <- jsonlite::fromJSON(kumo_metrics_path, simplifyDataFrame = FALSE)
  if (is.list(kumo_raw)) {
    kumo_bundle$rows <- kumo_raw
  }
}
data_bundle$kumo_tabular <- kumo_bundle

cross_path <- file.path(reports_dir, "cross_species_summary.csv")
cross_bundle <- list(available = FALSE, rows = list(), note = "")
if (file.exists(cross_path)) {
  cross_df <- read.csv(cross_path, stringsAsFactors = FALSE)
  cross_bundle$available <- TRUE
  cross_bundle$rows <- lapply(seq_len(nrow(cross_df)), function(i) {
    list(item = as.character(cross_df$item[i]), value = cross_df$value[i])
  })
  cross_bundle$note <- paste(
    "Species scores are the mean hold-out validation score across folds and fitted algorithms.",
    "Temperature importance is permutation importance recomputed on the saved combined-Med models.",
    "Suitable area is the count of study-range cells at or above the combined-Med TSS cutoff, or the Boyce cutoff when TSS is not available.",
    "2100 stacks replace thetao and tob with Bio-ORACLE temperature; oxygen and production stay at present CMEMS values.",
    "The mean percent change is sensitive to species whose present suitable area is very small.",
    "Gain cells are unsuitable now and suitable in 2100; loss cells are suitable now and unsuitable in 2100; stable cells are suitable in both.",
    "Percent gain and percent loss use the present suitable-cell count as the denominator.",
    "Centroids are the mean coordinates of binary suitable cells. Centroid shift is the great-circle distance in kilometres. Latitude shift is positive north."
  )
}
data_bundle$cross_species <- cross_bundle

maxnet_influence_path <- file.path(reports_dir, "maxnet_cross_species_influence.csv")
maxnet_response_path <- file.path(reports_dir, "maxnet_cross_species_response.csv")
maxnet_meta_path <- file.path(reports_dir, "maxnet_cross_species_meta.csv")
maxnet_bundle <- list(available = FALSE, influence = list(), response = list(), meta = list(), note = "")
if (file.exists(maxnet_influence_path) && file.exists(maxnet_response_path)) {
  inf <- read.csv(maxnet_influence_path, stringsAsFactors = FALSE)
  rsp <- read.csv(maxnet_response_path, stringsAsFactors = FALSE)
  maxnet_bundle$available <- TRUE
  maxnet_bundle$influence <- lapply(seq_len(nrow(inf)), function(i) as.list(inf[i, , drop = FALSE]))
  maxnet_bundle$response <- lapply(seq_len(nrow(rsp)), function(i) as.list(rsp[i, , drop = FALSE]))
  if (file.exists(maxnet_meta_path)) {
    meta_df <- read.csv(maxnet_meta_path, stringsAsFactors = FALSE)
    maxnet_bundle$meta <- lapply(seq_len(nrow(meta_df)), function(i) {
      list(item = as.character(meta_df$item[i]), value = as.character(meta_df$value[i]))
    })
  }
  maxnet_bundle$note <- paste(
    "Influence is the mean spatial-CV MAXNET permutation importance, averaged within each species and then across species.",
    "How a variable acts is the MAXNET response: predicted suitability as that variable moves across its study-range values while the other variables stay at the median.",
    "Response uses the saved combined-Med MAXNET models, or the spatial-CV MAXNET models when the combined fit has no MAXNET model.",
    "Correlation is Pearson r among the seven predictors on the Mediterranean study-range raster."
  )
}
data_bundle$maxnet_summary <- maxnet_bundle

json_data <- jsonlite::toJSON(data_bundle, auto_unbox = TRUE, null = "null", na = "null")

html_head <- '<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>Spatial block CV — SDM summary</title>
<style>
  :root { font-family: "Segoe UI", system-ui, sans-serif; font-size: 10pt; line-height: 1.35; color: #1a1a1a; }
  body { max-width: 56rem; margin: 1rem auto; padding: 0 0.75rem; }
  h1 { font-size: 1.15rem; font-weight: 600; margin: 0 0 0.35rem; border-bottom: 1px solid #ccc; padding-bottom: 0.25rem; }
  h2 { font-size: 0.95rem; margin: 0.75rem 0 0.25rem; font-weight: 600; }
  h3 { font-size: 0.88rem; margin: 0.5rem 0 0.15rem; font-weight: 600; }
  p, ul { margin: 0.25rem 0; }
  ul { padding-left: 1.2rem; }
  .meta { font-size: 8.5pt; color: #444; margin-bottom: 0.5rem; }
  .controls { display: flex; flex-wrap: wrap; gap: 0.75rem; align-items: center; margin: 0.5rem 0; }
  label { font-size: 9pt; font-weight: 600; }
  select { font-size: 9pt; min-width: 12rem; }
  table { width: 100%; border-collapse: collapse; margin: 0.35rem 0 0.5rem; font-size: 9pt; }
  th, td { border: 1px solid #bbb; padding: 0.15rem 0.35rem; text-align: right; }
  th { background: #f0f0f0; text-align: center; font-weight: 600; }
  td:first-child, th:first-child { text-align: left; }
  tr.mean td { font-weight: 600; background: #f8f8f8; }
  td.best { font-weight: 600; background: #e8f5e9; }
  figure { margin: 0.5rem 0; }
  figure img { max-width: 100%; height: auto; display: block; border: 1px solid #ccc; }
  figcaption { font-size: 8.5pt; color: #444; margin-top: 0.2rem; }
  .panel { display: none; }
  .panel.active { display: block; }
  .badge { display: inline-block; font-size: 8pt; padding: 0.05rem 0.35rem; border-radius: 3px; background: #eee; margin-left: 0.25rem; }
</style>
</head>
<body>
<h1>Spatial block cross-validation — species distribution models</h1>
<p class="meta" id="meta-line"></p>
<section id="panel-maxnet-summary">
  <h2>MaxEnt summary across fitted species</h2>
  <p class="meta" id="maxnet-summary-note"></p>
  <div id="maxnet-summary-body"></div>
</section>
<section id="panel-cross-species">
  <h2>Cross-species summary</h2>
  <p class="meta" id="cross-species-note"></p>
  <div id="cross-species-table"></div>
</section>
<div class="controls">
  <div><label for="sel-source">Dataset</label><br><select id="sel-source"></select></div>
  <div><label for="sel-species">Species</label><br><select id="sel-species"></select></div>
</div>
<section id="panel-data" class="panel active">
  <h2>1. Data (selection)</h2>
  <Scan id="data-blurb"></div>
  <div id="counts-table"></div>
</section>
<section id="panel-folds" class="panel active">
  <h2>2. Spatial CV folds</h2>
  <p>k = 5 · 100&nbsp;km blocks · EPSG:3035 · one block→fold map per dataset.</p>
  <figure><img id="fold-map" src="" alt="Fold map" width="900"><figcaption id="fold-cap"></figcaption></figure>
</section>
<section id="panel-results" class="panel active">
  <h2>3. Validation (hold-out folds)</h2>
  <div id="validation-table"></div>
  <h3>Model comparison (mean hold-out)</h3>
  <p class="meta" id="model-cmp-blurb">Algorithms from the spatial CV pipeline (<code>SPATIAL_CV_EXTRA_MODELS</code>); em dash if not fitted or missing from per-fold CSV.</p>
  <div id="model-comparison-table"></div>
  <figure id="spatial-cv-map-fig" style="display:none"><img id="spatial-cv-map-img" src="" alt="Spatial CV suitability map" width="900"><figcaption id="spatial-cv-map-cap">Kumo suitability (winner mean validation)</figcaption></figure>
</section>
<section id="panel-vi" class="panel active">
  <h2>4. Variable importance</h2>
  <p id="vi-blurb" class="meta"></p>
  <div id="vi-table"></div>
</section>
<section id="panel-combined-med">
  <h2>5. Combined Mediterranean final models</h2>
  <p>Multi-source calibration (GBIF presences + MEDITS / OBIS / Israel trawl PA where available), random 80/20 CV, <strong>full <code>STUDY_BBOX</code> projection</strong> on <code>data/env/sdm_env_stack.tif</code>. PA mode: GLM + MAXNET (production default); presence-only fallback: MAXNET.</p>
  <div class="controls">
    <div><label for="sel-combined-species">Species</label><br><select id="sel-combined-species"></select></div>
  </div>
  <div id="combined-med-blurb"></div>
  <div id="combined-med-counts"></div>
  <figure id="combined-map-fig" style="display:none"><img id="combined-map-img" src="" alt="Combined Med suitability" width="900"><figcaption>Ensemble mean suitability (EMmean)</figcaption></figure>
  <figure id="combined-vi-fig" style="display:none"><img id="combined-vi-img" src="" alt="Variable importance" width="720"><figcaption>Mean variable importance across algorithms</figcaption></figure>
  <div id="combined-vi-table"></div>
</section>
<section id="panel-kumo-tabular">
  <h2>5b. Kumo tabular (random holdout vs spatial 5-fold)</h2>
  <p id="kumo-tabular-blurb" class="meta"></p>
  <div id="kumo-tabular-table"></div>
</section>
<section id="panel-biooracle-2100">
  <h2>6. Climate 2100 — suitable range today vs 2100</h2>
  <p>Re-project saved <strong>combined Med</strong> biomod2 ensembles onto Bio-ORACLE 2100 temperature stacks (three RCP scenarios). Shown side by side with present-day suitability from the same ensemble.</p>
  <div class="controls">
    <div><label for="sel-bo-scenario">Scenario</label><br><select id="sel-bo-scenario"></select></div>
    <div><label for="sel-bo-species">Species</label><br><select id="sel-bo-species"></select></div>
  </div>
  <div id="biooracle-blurb"></div>
  <figure id="bo-current-fig" style="display:none"><img id="bo-current-img" src="" alt="Current suitability" width="900"><figcaption>Suitable range today — current suitability (present-day env stack)</figcaption></figure>
  <figure id="bo-future-fig" style="display:none"><img id="bo-future-img" src="" alt="2100 suitability" width="900"><figcaption id="bo-future-cap">Suitable range 2100 — projected ensemble suitability</figcaption></figure>
</section>
<section id="panel-env-cor">
  <h2>7. Environmental predictor correlation</h2>
  <p>Pearson <em>r</em> among the seven SDM layers on <code>data/env/sdm_env_stack.tif</code>, Mediterranean study bbox, random raster cells (pairwise complete).</p>
  <figure><img src="media/env_predictor_correlation.png" alt="Env predictor correlation heatmap" width="640"><figcaption id="env-cor-cap"></figcaption></figure>
  <div id="env-cor-table"></div>
</section>
<section>
  <h2>8. Methods (all sources)</h2>
  <ul>
    <li><strong>GBIF</strong> — presence-only; pseudo-background from env raster (not confirmed absences).</li>
    <li><strong>MEDITS</strong> — haul-level PA (species caught vs demersal hauls without species).</li>
    <li><strong>OBIS</strong> — PA only; absences from OBIS <code>absence: true</code> rows (<code>robis</code> / API <code>absence=include</code>); no PO fallback.</li>
    <li><strong>Israel trawl (TAU/IOLR)</strong> — haul-level PA from wide count matrices (<code>data/raw/israel_trawl/</code>); day vs night tows; absences = species not caught on sampled hauls with coordinates.</li>
    <li><strong>Combined final model</strong> — merge calibrated sources per species (<code>R/combined_med_pa_builder.R</code>); dedupe by location; PA if absences ≥ <code>OBIS_MIN_ABSENCES</code>, else PO MAXNET on presences; project entire Mediterranean bbox.</li>
    <li><strong>Predictors:</strong> seven layers on <code>data/env/sdm_env_stack.tif</code> (CMEMS + GEBCO).</li>
  </ul>
</section>
<script type="application/json" id="cv-data"></script>
<script>
const DATA = JSON.parse(document.getElementById("cv-data").textContent);
const selSource = document.getElementById("sel-source");
const selSpecies = document.getElementById("sel-species");
const selCombinedSpecies = document.getElementById("sel-combined-species");
const selBoScenario = document.getElementById("sel-bo-scenario");
const selBoSpecies = document.getElementById("sel-bo-species");
function habitatBadge(h) {
  return `<span class="badge">${h}</span>`;
}
function fmt(n) {
  if (n === null || n === undefined || Number.isNaN(n)) return "—";
  return Number(n).toLocaleString("en-US");
}
function speciesOptionsForSource(src) {
  return DATA.species;
}
function renderSourceOptions() {
  selSource.innerHTML = "";
  Object.keys(DATA.sources).forEach(key => {
    const o = document.createElement("option");
    o.value = key;
    o.textContent = DATA.sources[key].label + " (" + DATA.sources[key].kind + ")";
    selSource.appendChild(o);
  });
}
function renderSpeciesOptions() {
  const src = selSource.value;
  const opts = speciesOptionsForSource(src);
  selSpecies.innerHTML = "";
  opts.forEach(sp => {
    const o = document.createElement("option");
    o.value = sp.name;
    o.textContent = sp.name + " " + sp.habitat;
    selSpecies.appendChild(o);
  });
  if (!opts.length) {
    const o = document.createElement("option");
    o.value = "";
    o.textContent = "(no data for this source)";
    selSpecies.appendChild(o);
  }
}
function renderCounts() {
  const src = selSource.value;
  const sp = selSpecies.value;
  const blurb = document.getElementById("data-blurb");
  const spMeta = DATA.species.find(s => s.name === sp);
  const info = DATA.sources[src];
  if (!sp) {
    blurb.textContent = "No species with data for this dataset.";
    document.getElementById("counts-table").innerHTML = "";
    return;
  }
  blurb.innerHTML = `<em>${sp}</em>${habitatBadge(spMeta.habitat)} · <strong>${info.label}</strong> (${info.kind})`;
  const c = DATA.counts[sp][src];
  let html = "<table><tr><th>Metric</th><th>Value</th></tr>";
  if (src === "gbif") {
    html += `<tr><td>Modeled presences (folded)</td><td>${fmt(c.presences)}</td></tr>`;
    html += `<tr><td>Pseudo-background</td><td>${fmt(c.pseudo_bg)}</td></tr>`;
    if (c.skip_reason) html += `<tr><td>CV status</td><td>${c.skip_reason}</td></tr>`;
  } else if (src === "medits" || src === "israel_trawl_day" || src === "israel_trawl_night") {
    html += `<tr><td>Presences</td><td>${fmt(c.presences)}</td></tr>`;
    html += `<tr><td>Absences</td><td>${fmt(c.absences)}</td></tr>`;
    html += `<tr><td>Total PA</td><td>${fmt(c.total)}</td></tr>`;
    if (c.skip_reason) html += `<tr><td>CV status</td><td>${c.skip_reason}</td></tr>`;
  } else {
    html += `<tr><td>Raw OBIS presences</td><td>${fmt(c.raw_presences)}</td></tr>`;
    html += `<tr><td>Raw OBIS absences</td><td>${fmt(c.raw_absences)}</td></tr>`;
    html += `<tr><td>Modeled PA (CV table)</td><td>${fmt(c.modeled_presences)} / ${fmt(c.modeled_absences)}</td></tr>`;
    if (!c.obis_cv_ok && c.skip_reason) html += `<tr><td>OBIS CV</td><td>${c.skip_reason}</td></tr>`;
  }
  html += "</table>";
  document.getElementById("counts-table").innerHTML = html;
}
function israelSource(src) {
  return src === "israel_trawl_day" || src === "israel_trawl_night";
}
function renderFoldMap() {
  const src = selSource.value;
  const info = DATA.sources[src];
  const img = document.getElementById("fold-map");
  const cap = document.getElementById("fold-cap");
  const heading = document.querySelector("#panel-folds h2");
  const blurb = document.querySelector("#panel-folds p");
  if (israelSource(src)) {
    heading.textContent = "2. Israel folds cancelled";
    blurb.textContent = "k-fold CV is not used for Israel day or Israel night because the sample is too small.";
    img.removeAttribute("src");
    img.style.display = "none";
    cap.textContent = "Fold TSS/ROC scores are not reported for this dataset.";
    return;
  }
  heading.textContent = "2. Spatial CV folds";
  blurb.innerHTML = "k = 5 · 100&nbsp;km blocks · EPSG:3035 · one block→fold map per dataset.";
  img.style.display = "";
  img.src = info.fold_map;
  img.alt = info.label + " spatial CV folds";
  cap.textContent = info.label + " — shared block→fold assignment for all species in this source.";
}
function renderValidation() {
  const src = selSource.value;
  const sp = selSpecies.value;
  const key = src + "|" + sp;
  const block = DATA.validation[key];
  const el = document.getElementById("validation-table");
  const heading = document.querySelector("#panel-results h2");
  if (israelSource(src)) {
    heading.textContent = "3. Israel full-sample fit (fold scores not reported)";
    const c = (DATA.counts[sp] && DATA.counts[sp][src]) ? DATA.counts[sp][src] : {};
    const reason = c.skip_reason || "folds cancelled because the sample is too small; fold TSS/ROC not reported.";
    el.innerHTML = `<p class="meta">${reason}</p>`;
    return;
  }
  heading.textContent = "3. Validation (hold-out folds)";
  if (!block || !block.rows) {
    const c = (DATA.counts[sp] && DATA.counts[sp][src]) ? DATA.counts[sp][src] : {};
    const reason = c.skip_reason || "No per-fold CSV for this dataset × species (not run or insufficient records).";
    el.innerHTML = `<p class="meta">${reason}</p>`;
    return;
  }
  let html = "<table><tr><th>Fold</th>";
  block.columns.forEach(col => { html += `<th>${col}</th>`; });
  html += "</tr>";
  block.rows.forEach(row => {
    const cls = row.fold === "Mean" ? \' class="mean"\' : "";
    html += `<tr${cls}><td>${row.fold}</td>`;
    block.columns.forEach(col => {
      const k = col.replace(/ /g, "_");
      const v = row[k];
      html += `<td>${v === null || v === undefined ? "—" : Number(v).toFixed(3)}</td>`;
    });
    html += "</tr>";
  });
  html += "</table>";
  el.innerHTML = html;
}
function renderModelComparison() {
  const src = selSource.value;
  const sp = selSpecies.value;
  const key = src + "|" + sp;
  const block = DATA.model_comparison[key];
  const el = document.getElementById("model-comparison-table");
  const info = DATA.sources[src];
  if (israelSource(src)) {
    el.innerHTML = \'<p class="meta">Israel fold TSS/ROC scores are not reported. Models are fitted on the full Israel sample where record thresholds are met.</p>\';
    document.getElementById("model-cmp-blurb").textContent =
      info.label + " · folds cancelled because the sample is too small";
    renderSpatialCvMap();
    return;
  }
  if (!sp || !block || !block.rows || !block.rows.length) {
    el.innerHTML = \'<p class="meta">No model comparison for this dataset × species.</p>\';
    return;
  }
  const pri = block.primary_metric;
  const sec = block.secondary_metric;
  let bestPri = -Infinity;
  let bestSec = -Infinity;
  block.rows.forEach(r => {
    if (r.primary !== null && r.primary !== undefined && !Number.isNaN(r.primary) && r.primary > bestPri) {
      bestPri = r.primary;
    }
    if (r.secondary !== null && r.secondary !== undefined && !Number.isNaN(r.secondary) && r.secondary > bestSec) {
      bestSec = r.secondary;
    }
  });
  const hasBestPri = bestPri > -Infinity;
  const hasBestSec = bestSec > -Infinity;
  let html = "<table><tr><th>Algorithm</th><th>" + pri + " (mean)</th><th>" + sec + " (mean)</th></tr>";
  block.rows.forEach(r => {
    html += "<tr><td>" + r.algo + "</td>";
    const pv = r.primary;
    const sv = r.secondary;
    const priCls = hasBestPri && pv === bestPri ? \' class="best"\' : "";
    const secCls = hasBestSec && sv === bestSec ? \' class="best"\' : "";
    html += "<td" + priCls + ">" + (pv === null || pv === undefined || Number.isNaN(pv) ? "—" : Number(pv).toFixed(3)) + "</td>";
    html += "<td" + secCls + ">" + (sv === null || sv === undefined || Number.isNaN(sv) ? "—" : Number(sv).toFixed(3)) + "</td>";
    html += "</tr>";
  });
  html += "</table>";
  el.innerHTML = html;
  document.getElementById("model-cmp-blurb").textContent =
    info.label + " · mean validation across k=5 folds · " +
    pri + " + " + sec + " · pipeline: " + (info.comparison_algos || []).join(", ");
  renderSpatialCvMap();
}
function renderSpatialCvMap() {
  const src = selSource.value;
  const sp = selSpecies.value;
  const key = src + "|" + sp;
  const fig = document.getElementById("spatial-cv-map-fig");
  const img = document.getElementById("spatial-cv-map-img");
  if (!fig || !img || !DATA.spatial_cv_maps) {
    return;
  }
  const mapPath = DATA.spatial_cv_maps[key];
  if (mapPath) {
    img.src = mapPath;
    fig.style.display = "block";
    document.getElementById("spatial-cv-map-cap").textContent =
      "Kumo suitability map (trained on all folds; shown when Kumo wins mean validation).";
  } else {
    fig.style.display = "none";
  }
}
function renderEnvCor() {
  const panel = document.getElementById("panel-env-cor");
  if (!DATA.env_correlation) {
    panel.style.display = "none";
    return;
  }
  panel.style.display = "block";
  const ec = DATA.env_correlation;
  document.getElementById("env-cor-cap").textContent =
    "Sampled " + ec.n_cells.toLocaleString("en-US") + " cells · layers: " + ec.variables.join(", ");
  let html = "<table><caption class=\\"meta\\">Pearson r</caption><tr><th></th>";
  ec.variables.forEach(v => { html += `<th><code>${v}</code></th>`; });
  html += "</tr>";
  ec.variables.forEach((rowName, i) => {
    html += `<tr><th><code>${rowName}</code></th>`;
  const row = ec.matrix[i];
  ec.variables.forEach((_, j) => {
      const key = String(j);
      const v = row[key] !== undefined ? row[key] : row[j];
      html += `<td>${Number(v).toFixed(3)}</td>`;
    });
    html += "</tr>";
  });
  html += "</table>";
  document.getElementById("env-cor-table").innerHTML = html;
}
function renderVI() {
  const src = selSource.value;
  const sp = selSpecies.value;
  const key = src + "|" + sp;
  const rows = DATA.variable_importance[key] || [];
  const el = document.getElementById("vi-table");
  const kw = (DATA.kumo_spatial_cv_winners || []).find(
    r => r.source === src && r.species === sp && r.used_kumo_for_map === "yes"
  );
  document.getElementById("vi-blurb").textContent = rows.length
    ? (kw ? "Kumo won mean validation — permutation importance (kumo_perm_imp)." : "Mean across folds (biomod2_var_imp).")
    : "No variable-importance rows for this selection.";
  if (!rows.length) { el.innerHTML = ""; return; }
  let html = "<table><tr><th>Rank</th><th>Model</th><th>Variable</th><th>Importance</th></tr>";
  rows.forEach((r, i) => {
    html += `<tr><td>${i+1}</td><td>${r.model}</td><td><code>${r.variable}</code></td><td>${r.value.toFixed(4)}</td></tr>`;
  });
  html += "</table>";
  el.innerHTML = html;
}
function renderCombinedMedOptions() {
  if (!DATA.combined_med || !selCombinedSpecies) return;
  selCombinedSpecies.innerHTML = "";
  DATA.species.forEach(sp => {
    const o = document.createElement("option");
    o.value = sp.name;
    o.textContent = sp.name + " " + sp.habitat;
    selCombinedSpecies.appendChild(o);
  });
}
function renderCombinedMed() {
  if (!DATA.combined_med || !selCombinedSpecies) return;
  const sp = selCombinedSpecies.value;
  const block = DATA.combined_med[sp];
  const blurb = document.getElementById("combined-med-blurb");
  const counts = document.getElementById("combined-med-counts");
  const mapFig = document.getElementById("combined-map-fig");
  const viFig = document.getElementById("combined-vi-fig");
  if (!block) {
    blurb.innerHTML = \'<p class="meta">No combined-model metadata.</p>\';
    return;
  }
  const ok = block.status === "ok";
  blurb.innerHTML = ok
    ? `<p><em>${sp}</em> · mode <strong>${block.mode}</strong> · algorithms ${block.algorithms}</p>`
    : `<p class="meta"><em>${sp}</em> — ${block.status}: ${block.skip_reason || "—"}</p>`;
  let html = "<table><tr><th>Metric</th><th>Value</th></tr>";
  html += `<tr><td>Calibration presences</td><td>${fmt(block.n_presences)}</td></tr>`;
  html += `<tr><td>Calibration absences</td><td>${fmt(block.n_absences)}</td></tr>`;
  html += "</table>";
  counts.innerHTML = html;
  const mapImg = document.getElementById("combined-map-img");
  if (block.map_png) {
    mapImg.src = block.map_png;
    mapFig.style.display = "block";
  } else {
    mapFig.style.display = "none";
  }
  const viImg = document.getElementById("combined-vi-img");
  if (block.vi_png) {
    viImg.src = block.vi_png;
    viFig.style.display = "block";
  } else {
    viFig.style.display = "none";
  }
  const rows = block.variable_importance || [];
  const el = document.getElementById("combined-vi-table");
  if (!rows.length) {
    el.innerHTML = \'<p class="meta">No variable-importance table for this species.</p>\';
    return;
  }
  let vhtml = "<table><tr><th>Rank</th><th>Model</th><th>Variable</th><th>Importance</th></tr>";
  rows.forEach((r, i) => {
    vhtml += `<tr><td>${i+1}</td><td>${r.model}</td><td><code>${r.variable}</code></td><td>${Number(r.value).toFixed(4)}</td></tr>`;
  });
  vhtml += "</table>";
  el.innerHTML = vhtml;
}
function renderKumoTabular() {
  const blurb = document.getElementById("kumo-tabular-blurb");
  const el = document.getElementById("kumo-tabular-table");
  if (!blurb || !el) return;
  const block = DATA.kumo_tabular;
  if (!block || !block.rows || !block.rows.length) {
    blurb.textContent = block && block.note
      ? block.note + " Run scripts/run_kumo_tabular_all_species.py after combined Med status=ok species are ready."
      : "No Kumo tabular metrics JSON yet.";
    el.innerHTML = "";
    return;
  }
  blurb.textContent = block.note || "";
  const f3 = (x) => (x === null || x === undefined || Number.isNaN(Number(x))) ? "—" : Number(x).toFixed(3);
  const f1 = (x) => (x === null || x === undefined || Number.isNaN(Number(x))) ? "—" : Number(x).toFixed(1);
  let html = "<table><tr><th>Species</th><th>n_train</th><th>n_test</th><th>GLM TSS</th><th>GLM AUC</th><th>Kumo TSS</th><th>Kumo AUC</th><th>sec</th><th>RAM MB</th><th>Error</th></tr>";
  block.rows.forEach(r => {
    html += `<tr><td>${r.species || "—"}</td><td>${fmt(r.n_train)}</td><td>${fmt(r.n_test)}</td>`;
    html += `<td>${f3(r.glm_tss)}</td><td>${f3(r.glm_auc)}</td><td>${f3(r.kumo_tss)}</td><td>${f3(r.kumo_auc)}</td>`;
    html += `<td>${f1(r.wall_seconds)}</td><td>${f1(r.peak_ram_mb)}</td><td>${r.kumo_error || ""}</td></tr>`;
  });
  html += "</table>";
  el.innerHTML = html;
}
function renderBiooracleScenarioOptions() {
  if (!DATA.biooracle_2100 || !selBoScenario) return;
  selBoScenario.innerHTML = "";
  const scenarios = DATA.biooracle_2100.scenarios || {};
  Object.keys(scenarios).forEach(key => {
    const sc = scenarios[key];
    const o = document.createElement("option");
    o.value = sc.slug;
    o.textContent = sc.label;
    selBoScenario.appendChild(o);
  });
}
function renderBiooracleSpeciesOptions() {
  if (!DATA.biooracle_2100 || !selBoSpecies) return;
  selBoSpecies.innerHTML = "";
  DATA.species.forEach(sp => {
    const o = document.createElement("option");
    o.value = sp.name;
    o.textContent = sp.name + " " + sp.habitat;
    selBoSpecies.appendChild(o);
  });
}
function setBoFigure(figId, imgId, src) {
  const fig = document.getElementById(figId);
  const img = document.getElementById(imgId);
  if (src) {
    img.src = src;
    fig.style.display = "block";
  } else {
    fig.style.display = "none";
  }
}
function renderBiooracle2100() {
  const blurb = document.getElementById("biooracle-blurb");
  if (!DATA.biooracle_2100 || !blurb) return;
  const note = DATA.biooracle_2100.note || "";
  const sp = selBoSpecies ? selBoSpecies.value : "";
  const slug = selBoScenario ? selBoScenario.value : "";
  const key = sp + "|" + slug;
  const maps = (DATA.biooracle_2100.maps || {})[key];
  if (!maps) {
    blurb.innerHTML = `<p class="meta">${note}</p><p class="meta">No maps for <em>${sp}</em> · scenario <code>${slug}</code>. Run <code>R/run_biooracle_2100_change.R</code>.</p>`;
    setBoFigure("bo-current-fig", "bo-current-img", null);
    setBoFigure("bo-future-fig", "bo-future-img", null);
    const futCapEmpty = document.getElementById("bo-future-cap");
    if (futCapEmpty) futCapEmpty.textContent = "Suitable range 2100 — projected ensemble suitability";
    return;
  }
  blurb.innerHTML = `<p class="meta">${note}</p><p><em>${maps.species}</em> · ${maps.scenario_label}</p>`;
  setBoFigure("bo-current-fig", "bo-current-img", maps.current_png);
  setBoFigure("bo-future-fig", "bo-future-img", maps.future_png);
  const futCap = document.getElementById("bo-future-cap");
  if (futCap) {
    futCap.textContent = `Suitable range 2100 — projected suitability (${maps.scenario_label})`;
  }
}
function crossValue(item) {
  const rows = (DATA.cross_species && DATA.cross_species.rows) || [];
  const hit = rows.find(r => r.item === item);
  if (!hit || hit.value === null || hit.value === undefined || hit.value === "") return null;
  const n = Number(hit.value);
  return Number.isNaN(n) ? hit.value : n;
}
function fmtScore(n) {
  if (n === null || n === undefined || Number.isNaN(Number(n))) return "—";
  return Number(n).toFixed(3);
}
function fmtPct(n) {
  if (n === null || n === undefined || Number.isNaN(Number(n))) return "—";
  return Number(n).toFixed(2) + "%";
}
function fmtShare(n) {
  if (n === null || n === undefined || Number.isNaN(Number(n))) return "—";
  return (Number(n) * 100).toFixed(1) + "%";
}
function fmtCells(n) {
  if (n === null || n === undefined || Number.isNaN(Number(n))) return "—";
  return Number(n).toLocaleString("en-US", { maximumFractionDigits: 2 });
}
function fmtKm(n) {
  if (n === null || n === undefined || Number.isNaN(Number(n))) return "—";
  return Number(n).toFixed(2) + " km";
}
function maxnetLabel(v) {
  const labels = {
    thetao: "Near-surface temperature (thetao)",
    tob: "Bottom temperature (tob)",
    nppv: "Net primary production (nppv)",
    mlotst: "Mixed-layer depth (mlotst)",
    o2: "Oxygen (o2)",
    gebco_bathy: "Bathymetry (gebco_bathy)",
    gebco_slope: "Slope (gebco_slope)"
  };
  return labels[v] || v;
}
function renderMaxnetSummary() {
  const note = document.getElementById("maxnet-summary-note");
  const body = document.getElementById("maxnet-summary-body");
  if (!note || !body) return;
  const summary = DATA.maxnet_summary;
  if (!summary || !summary.available) {
    note.textContent = "MaxEnt summary is not available yet.";
    body.innerHTML = "";
    return;
  }
  note.textContent = summary.note || "";
  const inf = summary.influence || [];
  const rsp = summary.response || [];
  let html = "<h3>Most influential variables</h3><table><tr><th>Variable</th><th>Species</th><th>Mean importance</th><th>Median importance</th><th>Top predictor</th></tr>";
  inf.forEach(row => {
    html += `<tr><td>${maxnetLabel(row.variable)}</td><td>${fmt(row.n_species)}</td><td>${fmtScore(row.mean_importance)}</td><td>${fmtScore(row.median_importance)}</td><td>${fmt(row.n_top)} (${fmtShare(row.top_share)})</td></tr>`;
  });
  html += "</table><h3>How those variables act</h3><table><tr><th>Variable</th><th>Species</th><th>Most common response</th><th>Rises</th><th>Falls</th><th>Peaks</th><th>Flat</th></tr>";
  rsp.forEach(row => {
    html += `<tr><td>${maxnetLabel(row.variable)}</td><td>${fmt(row.n_species)}</td><td>${row.main_response} (${fmt(row.n_main)})</td><td>${fmt(row.n_rises)}</td><td>${fmt(row.n_falls)}</td><td>${fmt(row.n_peaks)}</td><td>${fmt(row.n_flat)}</td></tr>`;
  });
  html += "</table><h3>Predictor correlations</h3>";
  const ec = DATA.env_correlation;
  if (!ec) {
    html += "<p class=\\"meta\\">Correlation table is not available.</p>";
  } else {
    html += "<table><tr><th></th>";
    ec.variables.forEach(v => { html += `<th><code>${v}</code></th>`; });
    html += "</tr>";
    ec.variables.forEach((rowName, i) => {
      html += `<tr><th><code>${rowName}</code></th>`;
      const row = ec.matrix[i];
      ec.variables.forEach((_, j) => {
        const key = String(j);
        const v = row[key] !== undefined ? row[key] : row[j];
        html += `<td>${Number(v).toFixed(3)}</td>`;
      });
      html += "</tr>";
    });
    html += "</table>";
    const pairs = [];
    for (let i = 0; i < ec.variables.length; i++) {
      for (let j = i + 1; j < ec.variables.length; j++) {
        const row = ec.matrix[i];
        const key = String(j);
        const r = Number(row[key] !== undefined ? row[key] : row[j]);
        if (Math.abs(r) >= 0.5) pairs.push(`${ec.variables[i]} and ${ec.variables[j]} (r = ${r.toFixed(3)})`);
      }
    }
    html += pairs.length
      ? `<p>Pairs with |r| of at least 0.5: ${pairs.join("; ")}.</p>`
      : "<p>No predictor pair has |r| of at least 0.5.</p>";
  }
  body.innerHTML = html;
}
function renderCrossSpecies() {
  const note = document.getElementById("cross-species-note");
  const table = document.getElementById("cross-species-table");
  if (!note || !table) return;
  if (!DATA.cross_species || !DATA.cross_species.available) {
    note.textContent = "Cross-species summary is not available yet.";
    table.innerHTML = "";
    return;
  }
  note.textContent = DATA.cross_species.note || "";
  const nTemp = crossValue("temp_n_species");
  const nTop = crossValue("temperature_top_n");
  table.innerHTML = `
    <h3>Validation</h3>
    <table>
      <tr><th>Score</th><th>Species</th><th>Mean</th><th>Median</th></tr>
      <tr><td>MEDITS TSS</td><td>${fmt(crossValue("medits_tss_n_species"))}</td><td>${fmtScore(crossValue("medits_tss_mean"))}</td><td>${fmtScore(crossValue("medits_tss_median"))}</td></tr>
      <tr><td>GBIF Boyce</td><td>${fmt(crossValue("gbif_boyce_n_species"))}</td><td>${fmtScore(crossValue("gbif_boyce_mean"))}</td><td>${fmtScore(crossValue("gbif_boyce_median"))}</td></tr>
    </table>
    <h3>Temperature effect — combined Med importance</h3>
    <table>
      <tr><th>Predictor</th><th>Species</th><th>Mean importance</th><th>Median importance</th></tr>
      <tr><td>Near-surface temperature (thetao)</td><td>${fmt(nTemp)}</td><td>${fmtScore(crossValue("thetao_importance_mean"))}</td><td>${fmtScore(crossValue("thetao_importance_median"))}</td></tr>
      <tr><td>Bottom temperature (tob)</td><td>${fmt(nTemp)}</td><td>${fmtScore(crossValue("tob_importance_mean"))}</td><td>${fmtScore(crossValue("tob_importance_median"))}</td></tr>
    </table>
    <p>Temperature is the top predictor for ${fmt(nTop)} of ${fmt(nTemp)} species (${fmtShare(crossValue("temperature_top_share"))}).</p>
    <h3>2100 suitable-area change versus present</h3>
    <table>
      <tr><th>Scenario</th><th>Species</th><th>Mean change</th><th>Median change</th><th>Lose range</th><th>Gain range</th><th>Unchanged</th></tr>
      <tr><td>RCP 2.6</td><td>${fmt(crossValue("rcp26_n_species"))}</td><td>${fmtPct(crossValue("rcp26_mean_pct"))}</td><td>${fmtPct(crossValue("rcp26_median_pct"))}</td><td>${fmt(crossValue("rcp26_n_lose"))}</td><td>${fmt(crossValue("rcp26_n_gain"))}</td><td>${fmt(crossValue("rcp26_n_unchanged"))}</td></tr>
      <tr><td>RCP 4.5</td><td>${fmt(crossValue("rcp45_n_species"))}</td><td>${fmtPct(crossValue("rcp45_mean_pct"))}</td><td>${fmtPct(crossValue("rcp45_median_pct"))}</td><td>${fmt(crossValue("rcp45_n_lose"))}</td><td>${fmt(crossValue("rcp45_n_gain"))}</td><td>${fmt(crossValue("rcp45_n_unchanged"))}</td></tr>
      <tr><td>RCP 8.5</td><td>${fmt(crossValue("rcp85_n_species"))}</td><td>${fmtPct(crossValue("rcp85_mean_pct"))}</td><td>${fmtPct(crossValue("rcp85_median_pct"))}</td><td>${fmt(crossValue("rcp85_n_lose"))}</td><td>${fmt(crossValue("rcp85_n_gain"))}</td><td>${fmt(crossValue("rcp85_n_unchanged"))}</td></tr>
    </table>
    <h3 id="range-gain-loss-centroid">2100 gain, loss, stable cells, and centroid shift</h3>
    <p>Gain cells are unsuitable now and suitable in 2100. Loss cells are suitable now and unsuitable in 2100. Stable cells are suitable in both. Percent gain and percent loss use the present suitable-cell count as the denominator. The existing net suitable-cell percent is unchanged.</p>
    <table>
      <tr><th>Scenario</th><th>Species</th><th>Mean gain cells</th><th>Median gain cells</th><th>Mean loss cells</th><th>Median loss cells</th><th>Mean stable cells</th><th>Median stable cells</th><th>Mean gain</th><th>Median gain</th><th>Mean loss</th><th>Median loss</th></tr>
      <tr><td>RCP 2.6</td><td>${fmt(crossValue("rcp26_n_gainloss_species"))}</td><td>${fmtCells(crossValue("rcp26_mean_gain_cells"))}</td><td>${fmtCells(crossValue("rcp26_median_gain_cells"))}</td><td>${fmtCells(crossValue("rcp26_mean_loss_cells"))}</td><td>${fmtCells(crossValue("rcp26_median_loss_cells"))}</td><td>${fmtCells(crossValue("rcp26_mean_stable_cells"))}</td><td>${fmtCells(crossValue("rcp26_median_stable_cells"))}</td><td>${fmtPct(crossValue("rcp26_mean_pct_gain"))}</td><td>${fmtPct(crossValue("rcp26_median_pct_gain"))}</td><td>${fmtPct(crossValue("rcp26_mean_pct_loss"))}</td><td>${fmtPct(crossValue("rcp26_median_pct_loss"))}</td></tr>
      <tr><td>RCP 4.5</td><td>${fmt(crossValue("rcp45_n_gainloss_species"))}</td><td>${fmtCells(crossValue("rcp45_mean_gain_cells"))}</td><td>${fmtCells(crossValue("rcp45_median_gain_cells"))}</td><td>${fmtCells(crossValue("rcp45_mean_loss_cells"))}</td><td>${fmtCells(crossValue("rcp45_median_loss_cells"))}</td><td>${fmtCells(crossValue("rcp45_mean_stable_cells"))}</td><td>${fmtCells(crossValue("rcp45_median_stable_cells"))}</td><td>${fmtPct(crossValue("rcp45_mean_pct_gain"))}</td><td>${fmtPct(crossValue("rcp45_median_pct_gain"))}</td><td>${fmtPct(crossValue("rcp45_mean_pct_loss"))}</td><td>${fmtPct(crossValue("rcp45_median_pct_loss"))}</td></tr>
      <tr><td>RCP 8.5</td><td>${fmt(crossValue("rcp85_n_gainloss_species"))}</td><td>${fmtCells(crossValue("rcp85_mean_gain_cells"))}</td><td>${fmtCells(crossValue("rcp85_median_gain_cells"))}</td><td>${fmtCells(crossValue("rcp85_mean_loss_cells"))}</td><td>${fmtCells(crossValue("rcp85_median_loss_cells"))}</td><td>${fmtCells(crossValue("rcp85_mean_stable_cells"))}</td><td>${fmtCells(crossValue("rcp85_median_stable_cells"))}</td><td>${fmtPct(crossValue("rcp85_mean_pct_gain"))}</td><td>${fmtPct(crossValue("rcp85_median_pct_gain"))}</td><td>${fmtPct(crossValue("rcp85_mean_pct_loss"))}</td><td>${fmtPct(crossValue("rcp85_median_pct_loss"))}</td></tr>
    </table>
    <p>Binary suitable-cell centroids are compared present versus 2100. Centroid shift is the great-circle distance in kilometres. Latitude shift is positive north. A shift is left blank when either map has no suitable cells.</p>
    <table>
      <tr><th>Scenario</th><th>Species with shift</th><th>Blank shifts</th><th>Mean centroid shift</th><th>Median centroid shift</th><th>Mean latitude shift</th><th>Median latitude shift</th></tr>
      <tr><td>RCP 2.6</td><td>${fmt(crossValue("rcp26_n_shift"))}</td><td>${fmt(crossValue("rcp26_n_shift_blank"))}</td><td>${fmtKm(crossValue("rcp26_mean_centroid_shift_km"))}</td><td>${fmtKm(crossValue("rcp26_median_centroid_shift_km"))}</td><td>${fmtKm(crossValue("rcp26_mean_latitude_shift_km"))}</td><td>${fmtKm(crossValue("rcp26_median_latitude_shift_km"))}</td></tr>
      <tr><td>RCP 4.5</td><td>${fmt(crossValue("rcp45_n_shift"))}</td><td>${fmt(crossValue("rcp45_n_shift_blank"))}</td><td>${fmtKm(crossValue("rcp45_mean_centroid_shift_km"))}</td><td>${fmtKm(crossValue("rcp45_median_centroid_shift_km"))}</td><td>${fmtKm(crossValue("rcp45_mean_latitude_shift_km"))}</td><td>${fmtKm(crossValue("rcp45_median_latitude_shift_km"))}</td></tr>
      <tr><td>RCP 8.5</td><td>${fmt(crossValue("rcp85_n_shift"))}</td><td>${fmt(crossValue("rcp85_n_shift_blank"))}</td><td>${fmtKm(crossValue("rcp85_mean_centroid_shift_km"))}</td><td>${fmtKm(crossValue("rcp85_median_centroid_shift_km"))}</td><td>${fmtKm(crossValue("rcp85_mean_latitude_shift_km"))}</td><td>${fmtKm(crossValue("rcp85_median_latitude_shift_km"))}</td></tr>
    </table>
    <p>Blank centroid shifts: RCP 2.6, ${fmt(crossValue("rcp26_n_shift_blank"))} species; RCP 4.5, ${fmt(crossValue("rcp45_n_shift_blank"))} species; RCP 8.5, ${fmt(crossValue("rcp85_n_shift_blank"))} species.</p>`;
}
function refresh() {
  renderSpeciesOptions();
  renderCounts();
  renderFoldMap();
  renderValidation();
  renderModelComparison();
  renderVI();
  renderCombinedMedOptions();
  renderCombinedMed();
  renderKumoTabular();
  renderBiooracleScenarioOptions();
  renderBiooracleSpeciesOptions();
  renderBiooracle2100();
  renderEnvCor();
}
document.getElementById("meta-line").textContent =
  `${DATA.species.length} study species · Reports updated ${DATA.updated} · CMEMS + GEBCO env stack`;
renderMaxnetSummary();
renderCrossSpecies();
renderSourceOptions();
selSource.addEventListener("change", refresh);
selSpecies.addEventListener("change", () => { renderCounts(); renderValidation(); renderModelComparison(); renderVI(); });
if (selCombinedSpecies) {
  selCombinedSpecies.addEventListener("change", renderCombinedMed);
}
if (selBoScenario) {
  selBoScenario.addEventListener("change", renderBiooracle2100);
}
if (selBoSpecies) {
  selBoSpecies.addEventListener("change", renderBiooracle2100);
}
refresh();
</script>
</body>
</html>'

# Fix typos in template strings
html_head <- gsub("<Scan id=\"data-blurb\"></div>", "<div id=\"data-blurb\"></div>", html_head, fixed = TRUE)
html_head <- gsub("<motion id=\"vi-blurb\"></p>", "<p id=\"vi-blurb\"></p>", html_head, fixed = TRUE)
html <- html_head
html <- sub(
  "</head>",
  paste0("<script type=\"application/json\" id=\"cv-data\">", json_data, "</script>\n</head>"),
  html
)
html <- sub(
  '<script type="application/json" id="cv-data"></script>\n',
  "",
  html
)

out_path <- file.path(reports_dir, "spatial-cv-sdm-summary.html")
writeLines(html, out_path, useBytes = FALSE)
message("Wrote ", out_path)

copy_media <- function(src_name) {
  candidates <- c(
    file.path(store_media, src_name),
    file.path(PROJECT_ROOT, "docs/media", src_name),
    file.path(media_dir, src_name)
  )
  src <- candidates[file.exists(candidates)][1]
  if (is.na(src) || !nzchar(src)) {
    return(invisible(FALSE))
  }
  src <- normalizePath(src, winslash = "/", mustWork = TRUE)
  for (dest_dir in unique(c(media_dir, store_media, file.path(store_docs, "media")))) {
    dir.create(dest_dir, recursive = TRUE, showWarnings = FALSE)
    dest <- normalizePath(file.path(dest_dir, src_name), winslash = "/", mustWork = FALSE)
    if (!identical(src, dest) && file.exists(src)) {
      file.copy(src, dest, overwrite = TRUE)
    }
  }
  invisible(TRUE)
}
for (png in c(
  "spatial_cv_folds_gbif.png", "spatial_cv_folds_medits.png", "spatial_cv_folds_obis.png",
  "spatial_cv_folds_israel_trawl_day.png", "spatial_cv_folds_israel_trawl_night.png",
  "env_predictor_correlation.png"
)) {
  copy_media(png)
}
if (dir.exists(media_dir)) {
  comb_png <- list.files(media_dir, pattern = "^combined_med_.*\\.(png|PNG)$", full.names = FALSE)
  for (png in comb_png) {
    copy_media(png)
  }
}
bo_media <- file.path(media_dir, "biooracle_2100")
if (dir.exists(bo_media)) {
  bo_pngs <- list.files(bo_media, pattern = "\\.(png|PNG)$", full.names = TRUE)
  bo_dest_roots <- unique(c(
    file.path(store_media, "biooracle_2100"),
    file.path(store_docs, "media", "biooracle_2100"),
    file.path(dirname(PROJECT_ROOT), "media", "biooracle_2100")
  ))
  for (src in bo_pngs) {
    srcn <- normalizePath(src, winslash = "/", mustWork = TRUE)
    for (dest_dir in bo_dest_roots) {
      dir.create(dest_dir, recursive = TRUE, showWarnings = FALSE)
      dest <- normalizePath(file.path(dest_dir, basename(src)), winslash = "/", mustWork = FALSE)
      if (!identical(srcn, dest) && file.exists(srcn)) {
        file.copy(srcn, dest, overwrite = TRUE)
      }
    }
  }
}

cor_csv <- file.path(reports_dir, "env_predictor_correlation.csv")
if (file.exists(cor_csv)) {
  for (d in c(store_docs, file.path(dirname(PROJECT_ROOT), "media"))) {
    dir.create(d, recursive = TRUE, showWarnings = FALSE)
    file.copy(cor_csv, file.path(d, basename(cor_csv)), overwrite = TRUE)
  }
}
if (file.exists(kumo_metrics_path)) {
  kumo_src <- normalizePath(kumo_metrics_path, winslash = "/", mustWork = TRUE)
  for (d in c(store_docs)) {
    dir.create(d, recursive = TRUE, showWarnings = FALSE)
    dest <- normalizePath(file.path(d, basename(kumo_metrics_path)), winslash = "/", mustWork = FALSE)
    if (!identical(kumo_src, dest) && file.exists(kumo_src)) {
      file.copy(kumo_src, dest, overwrite = TRUE)
    }
  }
}

dests <- c(
  file.path(dirname(PROJECT_ROOT), "spatial-cv-sdm-summary.html"),
  file.path(store_docs, "spatial-cv-sdm-summary.html")
)
for (d in dests) {
  file.copy(out_path, d, overwrite = TRUE)
  message("Copied HTML -> ", d)
}
if (file.exists(cmp_csv_path)) {
  file.copy(cmp_csv_path, file.path(store_docs, basename(cmp_csv_path)), overwrite = TRUE)
}
for (d in c(file.path(dirname(PROJECT_ROOT), "media"), store_docs)) {
  md <- if (grepl("docs$", d)) file.path(d, "media") else d
  dir.create(md, recursive = TRUE, showWarnings = FALSE)
  if (dir.exists(media_dir)) {
    file.copy(list.files(media_dir, full.names = TRUE), md, overwrite = TRUE, recursive = FALSE)
  }
}