#!/usr/bin/env Rscript
# Final Mediterranean SDM — merged multi-source calibration + Med-wide projection.
#
# Usage:
#   Rscript R/run_combined_med_sdm.R
#   Rscript R/run_combined_med_sdm.R species="Boops boops"
#   Rscript R/run_combined_med_sdm.R smoke=1
#
# Outputs:
#   outputs/reports/combined_med_variable_importance.csv
#   outputs/reports/combined_med_fit_summary.csv
#   outputs/maps/<Species>/combined_med_ensemble.tif
#   outputs/reports/media/combined_med_<Species>_suitability.png
#   outputs/reports/media/combined_med_<Species>_var_importance.png

parse_combined_med_args <- function() {
  args <- commandArgs(trailingOnly = TRUE)
  out <- list(species = NULL, smoke = FALSE)
  for (a in args) {
    if (grepl("^species=", a)) {
      out$species <- strsplit(sub("^species=", "", a), ",", fixed = TRUE)[[1]]
      out$species <- trimws(out$species)
    }
    if (grepl("^smoke=", a)) {
      out$smoke <- as.logical(as.integer(sub("^smoke=", "", a)))
    }
  }
  out
}

combined_med_log <- function(...) {
  msg <- paste0(format(Sys.time(), "%Y-%m-%d %H:%M:%S %Z"), " | ", paste(..., collapse = " "))
  message(msg)
  log_path <- file.path(PROJECT_ROOT, "outputs/reports/combined_med_sdm_run.log")
  dir.create(dirname(log_path), recursive = TRUE, showWarnings = FALSE)
  cat(msg, "\n", file = log_path, append = TRUE)
}

combined_med_export_vi <- function(bm.mod, species, sp_name, mode, model_id) {
  algs <- if (identical(mode, "PO")) "MAXNET" else c("GLM", "MAXNET")
  rows <- list()
  for (alg in algs) {
    pat <- paste0("_", alg, "$")
    vi <- spatial_cv_vi_from_biomod(bm.mod, pat)
    if (!nrow(vi)) {
      next
    }
    for (i in seq_len(nrow(vi))) {
      rows[[length(rows) + 1L]] <- data.frame(
        species = species,
        sp_name = sp_name,
        mode = mode,
        modeling_id = model_id,
        model_metric = alg,
        variable = vi$variable[i],
        value = vi$value[i],
        fold = ifelse(is.na(vi$fold[i]), "pooled", as.character(vi$fold[i])),
        stringsAsFactors = FALSE
      )
    }
  }
  if (!length(rows)) {
    return(NULL)
  }
  dplyr::bind_rows(rows)
}

combined_med_vi_plot <- function(vi_df, out_png, title) {
  if (is.null(vi_df) || !nrow(vi_df)) {
    return(invisible(FALSE))
  }
  top <- vi_df %>%
    dplyr::filter(!is.na(.data$value)) %>%
    dplyr::group_by(.data$variable) %>%
    dplyr::summarise(value = mean(.data$value, na.rm = TRUE), .groups = "drop") %>%
    dplyr::arrange(dplyr::desc(.data$value))
  top <- utils::head(top, 7L)

  png(out_png, width = 720, height = 480, res = 120)
  on.exit(grDevices::dev.off(), add = TRUE)
  par(mar = c(8, 4, 3, 2))
  barplot(
    top$value,
    names.arg = top$variable,
    las = 2,
    col = "#4a90d9",
    main = title,
    ylab = "biomod2 var. importance"
  )
  invisible(TRUE)
}

combined_med_fallback_emmean_tif <- function(bm.proj, work_dir) {
  sp_dirs <- list.dirs(work_dir, recursive = FALSE, full.names = TRUE)
  if (!length(sp_dirs)) {
    sp_dirs <- work_dir
  } else {
    sp_dirs <- sp_dirs[!grepl("^\\.BIOMOD", basename(sp_dirs))]
  }
  proj_dirs <- unlist(lapply(sp_dirs, function(sd) {
    list.dirs(sd, recursive = FALSE, full.names = TRUE)
  }))
  proj_dirs <- proj_dirs[grepl("^proj_", basename(proj_dirs))]
  if (!length(proj_dirs)) {
    return(NULL)
  }
  stack_tifs <- character()
  for (pd in proj_dirs) {
    cand <- list.files(
      pd,
      pattern = "\\.tif$",
      full.names = TRUE,
      ignore.case = TRUE
    )
    cand <- cand[!grepl("ClampingMask", cand, ignore.case = TRUE)]
    stack_tifs <- c(stack_tifs, cand)
  }
  if (!length(stack_tifs)) {
    return(NULL)
  }
  stack_tif <- stack_tifs[[1L]]
  r_stack <- terra::rast(stack_tif)
  if (terra::nlyr(r_stack) < 1L) {
    return(NULL)
  }
  r_mean <- terra::mean(r_stack, na.rm = TRUE)
  terra::names(r_mean) <- "EMmean_manual"
  out_tif <- file.path(dirname(stack_tif), "proj_med_current_EMmean_manual.tif")
  terra::writeRaster(r_mean, out_tif, overwrite = TRUE)
  combined_med_log("FALLBACK EMmean manual mean of", terra::nlyr(r_stack), "layers ->", out_tif)
  out_tif
}

combined_med_project_ensemble <- function(bm.mod, env, presence_only, work_dir = ".") {
  roc_metric <- "ROC"
  if (requireNamespace("biomod2", quietly = TRUE)) {
    v <- as.character(utils::packageVersion("biomod2"))
    if (utils::compareVersion(v, "4.3.0") >= 0) {
      roc_metric <- "AUCroc"
    }
  }
  metrics <- if (isTRUE(presence_only)) {
    c("BOYCE", roc_metric)
  } else {
    c("TSS", roc_metric)
  }
  metric_select <- if (isTRUE(presence_only)) roc_metric else "TSS"
  bm.proj <- biomod2::BIOMOD_Projection(
    bm.mod = bm.mod,
    proj.name = "med_current",
    new.env = env,
    models.chosen = "all",
    nb.cpu = 1L
  )
  em_ok <- tryCatch(
    {
      bm.em <- biomod2::BIOMOD_EnsembleModeling(
        bm.mod = bm.mod,
        models.chosen = "all",
        em.by = "all",
        em.algo = "EMmean",
        metric.select = metric_select,
        metric.eval = metrics,
        var.import = 0L,
        nb.cpu = 1L,
        seed.val = 42L,
        do.progress = FALSE
      )
      bm.em.proj <- biomod2::BIOMOD_EnsembleForecasting(
        bm.em = bm.em,
        bm.proj = bm.proj,
        models.chosen = "all",
        nb.cpu = 1L
      )
      list(ensemble.mod = bm.em, ensemble.proj = bm.em.proj, fallback_tif = NULL)
    },
    error = function(e) {
      combined_med_log("WARN ensemble failed —", conditionMessage(e), "| using manual EMmean")
      fb <- combined_med_fallback_emmean_tif(bm.proj, work_dir)
      list(ensemble.mod = NULL, ensemble.proj = NULL, fallback_tif = fb)
    }
  )
  list(
    single.proj = bm.proj,
    ensemble.mod = em_ok$ensemble.mod,
    ensemble.proj = em_ok$ensemble.proj,
    fallback_tif = em_ok$fallback_tif
  )
}

combined_med_map_plot <- function(r, pa_pres, out_png, title) {
  png(out_png, width = 1400, height = 900, res = 120)
  on.exit(grDevices::dev.off(), add = TRUE)
  terra::plot(r, main = title)
  if (!is.null(pa_pres) && nrow(pa_pres)) {
    graphics::points(pa_pres$x, pa_pres$y, pch = 16, cex = 0.25, col = "#00cccc80")
  }
  invisible(TRUE)
}

run_one_combined_med <- function(species, env, reports_dir, maps_root, media_dir) {
  sp_name <- gsub(" ", ".", species)
  summary_path <- file.path(reports_dir, "combined_med_fit_summary.csv")
  if (file.exists(summary_path)) {
    prev <- utils::read.csv(summary_path, stringsAsFactors = FALSE)
    hit <- prev$species == species
    if (any(hit) && prev$status[hit][1] %in% c("ok", "skipped")) {
      combined_med_log("SKIP", species, "— existing combined Med summary row")
      row <- prev[hit, , drop = FALSE][1, , drop = FALSE]
      return(list(
        species = species,
        status = row$status,
        mode = if ("mode" %in% names(row)) row$mode else NA_character_,
        algorithms = if ("algorithms" %in% names(row)) row$algorithms else NA_character_,
        n_presences = if ("n_presences" %in% names(row)) row$n_presences else NA_integer_,
        n_absences = if ("n_absences" %in% names(row)) row$n_absences else NA_integer_,
        skip_reason = if ("skip_reason" %in% names(row)) row$skip_reason else NA_character_,
        map_tif = if ("map_tif" %in% names(row)) row$map_tif else NA_character_,
        map_png = if ("map_png" %in% names(row)) row$map_png else NA_character_,
        vi = {
          vi_path_prev <- file.path(reports_dir, "combined_med_variable_importance.csv")
          if (file.exists(vi_path_prev)) {
            prev_vi <- utils::read.csv(vi_path_prev, stringsAsFactors = FALSE)
            prev_vi[prev_vi$species == species, , drop = FALSE]
          } else {
            NULL
          }
        }
      ))
    }
  }
  built <- build_combined_med_pa_table(species)
  meta <- built$meta
  if (!isTRUE(built$ok)) {
    combined_med_log("SKIP", species, "—", meta$skip_reason)
    return(list(
      species = species,
      status = "skipped",
      skip_reason = meta$skip_reason,
      meta = meta
    ))
  }

  pa <- built$pa
  mode <- meta$mode
  combined_med_log(
    "FIT", species, "| mode=", mode,
    "| pres=", meta$n_presences, " abs=", meta$n_absences,
    "| algos=", paste(meta$algorithms, collapse = "+")
  )

  model_dir <- file.path(OUT_MODELS, sp_name, "combined_med_final")
  modeling_id <- "combined_med_final"

  presence_only <- identical(mode, "PO")

  wf <- tryCatch(
    with_biomod_workdir(model_dir, {
      if (isTRUE(presence_only)) {
        pres <- pa %>% dplyr::filter(.data$presence == 1L)
        bm.format <- biomod2_format_sdm_data(pres, env, sp_name)
      } else {
        bm.format <- biomod2_format_pa_data(pa, env, sp_name, filter.raster = TRUE)
      }

      models_use <- if (isTRUE(presence_only)) {
        c("MAXNET")
      } else {
        c("GLM", "MAXNET")
      }

      roc_metric <- "ROC"
      if (requireNamespace("biomod2", quietly = TRUE)) {
        v <- as.character(utils::packageVersion("biomod2"))
        if (utils::compareVersion(v, "4.3.0") >= 0) {
          roc_metric <- "AUCroc"
        }
      }
      metrics_eval <- if (isTRUE(presence_only)) {
        c("BOYCE", roc_metric)
      } else {
        c("TSS", roc_metric)
      }

      bm.mod <- biomod2::BIOMOD_Modeling(
        bm.format = bm.format,
        modeling.id = modeling_id,
        models = models_use,
        CV.strategy = "random",
        CV.nb.rep = 2L,
        CV.perc = 0.8,
        CV.do.full.models = FALSE,
        OPT.strategy = "bigboss",
        metric.eval = metrics_eval,
        var.import = 0L,
        nb.cpu = 1L,
        seed.val = 42L
      )

      ens <- combined_med_project_ensemble(bm.mod, env, presence_only, work_dir = model_dir)
      vi_chunk <- combined_med_export_vi(bm.mod, species, sp_name, mode, modeling_id)
      list(
        bm.mod = bm.mod,
        ens = ens,
        pres = if (isTRUE(presence_only)) pres else pa[pa$presence == 1L, ],
        vi = vi_chunk
      )
    }),
    error = function(e) {
      combined_med_log("ERROR", species, "—", conditionMessage(e))
      NULL
    }
  )

  if (is.null(wf)) {
    return(list(
      species = species,
      status = "error",
      skip_reason = "biomod2 fit or projection failed",
      meta = meta
    ))
  }

  ev <- tryCatch(as.data.frame(biomod2::get_evaluations(wf$bm.mod)), error = function(e) NULL)
  vi_chunk <- wf$vi

  map_dir <- file.path(maps_root, sp_name)
  dir.create(map_dir, recursive = TRUE, showWarnings = FALSE)
  tif_out <- file.path(map_dir, "combined_med_ensemble.tif")

  tif_src <- find_ensemble_projection_tif(model_dir)
  if (!is.null(tif_src) && file.exists(tif_src)) {
    file.copy(tif_src, tif_out, overwrite = TRUE)
  } else {
    combined_med_log("WARN", species, "— ensemble GeoTIFF not found under", model_dir)
  }

  r <- if (file.exists(tif_out)) terra::rast(tif_out) else NULL
  map_png <- file.path(media_dir, paste0("combined_med_", sp_name, "_suitability.png"))
  if (!is.null(r)) {
    combined_med_map_plot(
      r,
      wf$pres,
      map_png,
      paste0(species, " — combined Mediterranean suitability (EMmean)")
    )
  }

  vi_png <- file.path(media_dir, paste0("combined_med_", sp_name, "_var_importance.png"))
  if (!is.null(vi_chunk)) {
    combined_med_vi_plot(
      vi_chunk,
      vi_png,
      paste0(species, " — variable importance (", mode, ")")
    )
  }

  list(
    species = species,
    status = "ok",
    mode = mode,
    algorithms = paste(meta$algorithms, collapse = "+"),
    n_presences = meta$n_presences,
    n_absences = meta$n_absences,
    sources_json = jsonlite::toJSON(meta$sources, auto_unbox = TRUE),
    map_tif = if (file.exists(tif_out)) tif_out else NA_character_,
    map_png = if (file.exists(map_png)) map_png else NA_character_,
    vi_png = if (file.exists(vi_png)) vi_png else NA_character_,
    meta = meta,
    evaluations = ev,
    vi = vi_chunk
  )
}

# --- main (skipped when sourced) ---------------------------------------------
if (sys.nframe() > 0L) {
  invisible(TRUE)
} else {

# --- setup -------------------------------------------------------------------
source("R/config.R")
setwd(PROJECT_ROOT)
source("R/00_packages.R")
source("R/biomod2_v4_helpers.R")
source("R/biomod2_v4_helpers_spatial.R")
source("R/combined_med_pa_builder.R")

suppressPackageStartupMessages({
  library(dplyr)
  library(terra)
})
if (!requireNamespace("tidyr", quietly = TRUE)) {
  utils::install.packages("tidyr", repos = "https://cloud.r-project.org")
}
if (!requireNamespace("tibble", quietly = TRUE)) {
  utils::install.packages("tibble", repos = "https://cloud.r-project.org")
}
suppressPackageStartupMessages(library(tidyr))
suppressPackageStartupMessages(library(tibble))
if (!requireNamespace("jsonlite", quietly = TRUE)) {
  utils::install.packages("jsonlite", repos = "https://cloud.r-project.org")
}

`%||%` <- function(a, b) if (is.null(a)) b else a

cli <- parse_combined_med_args()
species_vec <- cli$species %||% DATASET_SPECIES
if (isTRUE(cli$smoke) && is.null(cli$species)) {
  species_vec <- DATASET_SPECIES[1L]
}
if (isTRUE(cli$smoke)) {
  MAX_RECORDS <- 400L
  SDM_BACKGROUND_POINTS <- 1500L
}

combined_med_log("START combined Med SDM | n_species=", length(species_vec))
combined_med_log(
  "Env: ", file.path(ENV_DIR, "sdm_env_stack.tif"),
  "| bbox STUDY_BBOX lon ", STUDY_BBOX$xmin, "–", STUDY_BBOX$xmax,
  " lat ", STUDY_BBOX$ymin, "–", STUDY_BBOX$ymax
)

env <- load_sdm_env_stack(bbox = STUDY_BBOX)
combined_med_log("Predictors in stack:", paste(names(env), collapse = ", "))

reports_dir <- file.path(PROJECT_ROOT, "outputs/reports")
media_dir <- file.path(reports_dir, "media")
maps_root <- file.path(PROJECT_ROOT, OUT_MAPS)
dir.create(reports_dir, recursive = TRUE, showWarnings = FALSE)
dir.create(media_dir, recursive = TRUE, showWarnings = FALSE)
dir.create(maps_root, recursive = TRUE, showWarnings = FALSE)

results <- lapply(species_vec, function(sp) {
  run_one_combined_med(sp, env, reports_dir, maps_root, media_dir)
})

fit_summary <- dplyr::bind_rows(lapply(results, function(r) {
  data.frame(
    species = r$species,
    status = r$status,
    mode = r$mode %||% NA_character_,
    algorithms = r$algorithms %||% NA_character_,
    n_presences = r$n_presences %||% NA_integer_,
    n_absences = r$n_absences %||% NA_integer_,
    skip_reason = r$skip_reason %||% NA_character_,
    map_tif = r$map_tif %||% NA_character_,
    map_png = r$map_png %||% NA_character_,
    stringsAsFactors = FALSE
  )
}))
summary_path <- file.path(reports_dir, "combined_med_fit_summary.csv")
if (file.exists(summary_path) && !identical(sort(unique(species_vec)), sort(DATASET_SPECIES))) {
  prev <- utils::read.csv(summary_path, stringsAsFactors = FALSE)
  keep <- prev[!prev$species %in% fit_summary$species, , drop = FALSE]
  fit_summary <- dplyr::bind_rows(keep, fit_summary)
}
utils::write.csv(fit_summary, summary_path, row.names = FALSE)
combined_med_log("Wrote", summary_path)

vi_all <- dplyr::bind_rows(lapply(results, function(r) r$vi %||% NULL))
vi_path <- file.path(reports_dir, "combined_med_variable_importance.csv")
if (file.exists(vi_path) && nrow(vi_all) && !identical(sort(unique(species_vec)), sort(DATASET_SPECIES))) {
  prev_vi <- utils::read.csv(vi_path, stringsAsFactors = FALSE)
  keep_vi <- prev_vi[!prev_vi$species %in% vi_all$species, , drop = FALSE]
  vi_all <- dplyr::bind_rows(keep_vi, vi_all)
}
if (nrow(vi_all)) {
  utils::write.csv(vi_all, vi_path, row.names = FALSE)
  combined_med_log("Wrote VI", nrow(vi_all), "rows ->", vi_path)
} else {
  combined_med_log("No variable importance rows exported")
}

combined_med_log(
  "DONE | ok=", sum(fit_summary$status == "ok"),
  " skipped=", sum(fit_summary$status == "skipped"),
  " error=", sum(fit_summary$status == "error")
)

}