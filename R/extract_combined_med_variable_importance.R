#!/usr/bin/env Rscript
# Recompute combined-Med variable importance from saved models.
# Combined fits used var.import = 0, so permutation importance is recomputed here.
# Usage: Rscript R/extract_combined_med_variable_importance.R

source("R/config.R")
setwd(PROJECT_ROOT)
source("R/00_packages.R")
source("R/biomod2_v4_helpers.R")
source("R/biomod2_v4_helpers_spatial.R")
source("R/combined_med_future_projection.R")

suppressPackageStartupMessages({
  library(dplyr)
})

reports_dir <- file.path(PROJECT_ROOT, "outputs/reports")
fit_path <- file.path(reports_dir, "combined_med_fit_summary.csv")
if (!file.exists(fit_path)) {
  stop("Missing combined_med_fit_summary.csv", call. = FALSE)
}
fit <- utils::read.csv(fit_path, stringsAsFactors = FALSE)
ok <- fit[fit$status == "ok", , drop = FALSE]

algo_from_name <- function(mn) {
  if (grepl("_GLM$", mn)) return("GLM")
  if (grepl("_MAXNET$", mn)) return("MAXNET")
  NA_character_
}

rows <- list()
failed <- character()
for (i in seq_len(nrow(ok))) {
  species <- ok$species[i]
  sp_name <- gsub(" ", ".", species)
  mode <- if ("mode" %in% names(ok)) ok$mode[i] else "PA"
  model_dir <- file.path(PROJECT_ROOT, OUT_MODELS, sp_name, "combined_med_final")
  message(format(Sys.time(), "%H:%M:%S"), " VI ", i, "/", nrow(ok), " ", species)
  chunk <- tryCatch(
    with_biomod_workdir(model_dir, {
      bm.mod <- combined_med_load_biomod_out(
        model_dir, sp_name, "combined_med_final", "models"
      )
      expl <- biomod2::get_formal_data(bm.mod, "expl.var")
      vars <- biomod2::get_formal_data(bm.mod, "expl.var.names")
      built <- biomod2::get_built_models(bm.mod)
      out_rows <- list()
      for (mn in built) {
        alg <- algo_from_name(mn)
        if (is.na(alg)) next
        obj_path <- file.path(sp_name, "models", "combined_med_final", mn)
        if (!file.exists(obj_path)) next
        e <- new.env(parent = emptyenv())
        load(obj_path, envir = e)
        obj <- e[[mn]]
        if (is.null(obj)) obj <- e[[ls(e)[1]]]
        vi <- biomod2::bm_VariablesImportance(
          bm.model = obj,
          expl.var = expl,
          variables = vars,
          method = "full_rand",
          nb.rep = 1
        )
        vi_df <- as.data.frame(vi)
        fold <- spatial_cv_run_fold_from_name(mn)
        for (j in seq_len(nrow(vi_df))) {
          out_rows[[length(out_rows) + 1L]] <- data.frame(
            species = species,
            sp_name = sp_name,
            mode = mode,
            modeling_id = "combined_med_final",
            model_metric = alg,
            variable = as.character(vi_df$expl.var[j]),
            value = as.numeric(vi_df$var.imp[j]),
            fold = ifelse(is.na(fold), "pooled", as.character(fold)),
            stringsAsFactors = FALSE
          )
        }
      }
      if (!length(out_rows)) {
        return(NULL)
      }
      dplyr::bind_rows(out_rows)
    }),
    error = function(e) {
      message("ERROR ", species, " — ", conditionMessage(e))
      NULL
    }
  )
  if (is.null(chunk) || !nrow(chunk)) {
    failed <- c(failed, species)
  } else {
    rows[[length(rows) + 1L]] <- chunk
  }
}

vi_all <- if (length(rows)) dplyr::bind_rows(rows) else data.frame()
out_path <- file.path(reports_dir, "combined_med_variable_importance.csv")
if (!nrow(vi_all)) {
  stop("No variable importance rows recomputed; leaving existing table unchanged", call. = FALSE)
}
utils::write.csv(vi_all, out_path, row.names = FALSE)
message(
  "Wrote ", nrow(vi_all), " rows, ",
  length(unique(vi_all$species)), " species -> ", out_path
)
if (length(failed)) {
  message("No VI for ", length(failed), " species: ", paste(failed, collapse = "; "))
}
