needed_pkgs <- c(
  "dplyr", "readr", "terra", "sf", "ggplot2",
  "sdmpredictors", "biomod2"
)

for (p in needed_pkgs) {
  if (!requireNamespace(p, quietly = TRUE)) {
    message("Installing ", p, " ...")
    utils::install.packages(p, repos = "https://cloud.r-project.org")
  }
}

invisible(lapply(needed_pkgs, library, character.only = TRUE))

# Optional backends for spatial CV extra models (RF, XGBOOST, GAM via biomod2).
spatial_cv_suggested_pkgs <- c("randomForest", "xgboost", "mgcv")

#' Message once per session if optional spatial-CV model packages are missing.
suggest_spatial_cv_model_packages <- function(pkgs = spatial_cv_suggested_pkgs) {
  missing <- pkgs[!vapply(pkgs, requireNamespace, logical(1L), quietly = TRUE)]
  if (length(missing)) {
    message(
      "Optional packages for spatial CV (RF / XGBOOST / GAM): install ",
      paste(missing, collapse = ", "),
      " — e.g. install.packages(c(",
      paste(sprintf('"%s"', missing), collapse = ", "),
      "))"
    )
  }
  invisible(missing)
}

if (isTRUE(get0("SPATIAL_CV_EXTRA_MODELS", ifnotfound = FALSE))) {
  suggest_spatial_cv_model_packages()
}