#!/usr/bin/env Rscript
# Recompute permutation importance for older combined-Med models that current
# biomod2 cannot score with bm_VariablesImportance.
# Importance is 1 - Pearson correlation between original and shuffled predictions.

source("R/config.R")
setwd(PROJECT_ROOT)
source("R/00_packages.R")
source("R/biomod2_v4_helpers.R")
source("R/biomod2_v4_helpers_spatial.R")
source("R/combined_med_future_projection.R")

suppressPackageStartupMessages(library(dplyr))

legacy_species <- c(
  "Boops boops", "Engraulis encrasicolus", "Sardina pilchardus",
  "Trachurus mediterraneus", "Mullus surmuletus", "Micromesistius poutassou",
  "Sparus aurata", "Pagrus pagrus", "Sardinella aurita"
)

predict_formal <- function(fit, expl, alg) {
  if (identical(alg, "GLM")) {
    return(as.numeric(stats::predict(fit, newdata = expl, type = "response")))
  }
  as.numeric(stats::predict(fit, newdata = expl, clamp = TRUE, type = "logistic"))
}

perm_importance <- function(fit, expl, alg) {
  set.seed(42L)
  pred0 <- predict_formal(fit, expl, alg)
  rows <- lapply(names(expl), function(v) {
    expl2 <- expl
    expl2[[v]] <- sample(expl2[[v]])
    pred1 <- predict_formal(fit, expl2, alg)
    data.frame(
      variable = v,
      value = 1 - stats::cor(pred0, pred1, use = "complete.obs"),
      stringsAsFactors = FALSE
    )
  })
  dplyr::bind_rows(rows)
}

fit <- utils::read.csv("outputs/reports/combined_med_fit_summary.csv", stringsAsFactors = FALSE)
rows <- list()
for (species in legacy_species) {
  sp_name <- gsub(" ", ".", species)
  mode <- fit$mode[fit$species == species][1]
  model_dir <- file.path(OUT_MODELS, sp_name, "combined_med_final")
  message("LEGACY VI ", species)
  chunk <- with_biomod_workdir(model_dir, {
    bm.mod <- combined_med_load_biomod_out(model_dir, sp_name, "combined_med_final", "models")
    expl <- as.data.frame(biomod2::get_formal_data(bm.mod, "expl.var"))
    built <- biomod2::get_built_models(bm.mod)
    out <- list()
    for (mn in built) {
      alg <- if (grepl("_GLM$", mn)) "GLM" else if (grepl("_MAXNET$", mn)) "MAXNET" else NA_character_
      if (is.na(alg)) next
      e <- new.env(parent = emptyenv())
      load(file.path(sp_name, "models", "combined_med_final", mn), envir = e)
      obj <- e[[mn]]
      fit_obj <- biomod2::get_formal_model(obj)
      vi <- perm_importance(fit_obj, expl, alg)
      fold <- spatial_cv_run_fold_from_name(mn)
      vi$species <- species
      vi$sp_name <- sp_name
      vi$mode <- mode
      vi$modeling_id <- "combined_med_final"
      vi$model_metric <- alg
      vi$fold <- ifelse(is.na(fold), "pooled", as.character(fold))
      out[[length(out) + 1L]] <- vi[, c(
        "species", "sp_name", "mode", "modeling_id", "model_metric", "variable", "value", "fold"
      )]
    }
    dplyr::bind_rows(out)
  })
  rows[[length(rows) + 1L]] <- chunk
}

legacy <- dplyr::bind_rows(rows)
vi_path <- "outputs/reports/combined_med_variable_importance.csv"
current <- utils::read.csv(vi_path, stringsAsFactors = FALSE)
current <- current[!current$species %in% legacy_species, , drop = FALSE]
current$fold <- as.character(current$fold)
legacy$fold <- as.character(legacy$fold)
out <- dplyr::bind_rows(current, legacy)
utils::write.csv(out, vi_path, row.names = FALSE)
message("Wrote ", nrow(out), " rows, ", length(unique(out$species)), " species")
