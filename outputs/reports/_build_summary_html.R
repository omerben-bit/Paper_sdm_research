# Regenerate spatial-cv-sdm-summary.html from per-fold CSVs + variable importance.
# Run from PROJECT_ROOT: Rscript outputs/reports/_build_summary_html.R

source("R/config.R")
setwd(PROJECT_ROOT)

vi <- read.csv("outputs/reports/spatial_cv_variable_importance.csv", stringsAsFactors = FALSE)
reports_dir <- "outputs/reports"

run_ts <- format(file.info(file.path(reports_dir, "spatial_cv_sdm_run.log"))$mtime, "%Y-%m-%d %H:%M IST")

detect_algos <- function(source) {
  path <- file.path(reports_dir, sprintf("spatial_cv_%s_all_species.csv", source))
  if (!file.exists(path)) return(character())
  d <- read.csv(path, stringsAsFactors = FALSE)
  unique(d$algo)
}

gbif_algos <- detect_algos("gbif")
med_algos <- detect_algos("medits")
extra_models <- length(setdiff(c(gbif_algos, med_algos), c("MAXNET", "GLM"))) > 0

gbif_algo_order <- c("MAXNET", "RF", "GAM")
gbif_algos <- gbif_algo_order[gbif_algo_order %in% gbif_algos]
if (!length(gbif_algos)) gbif_algos <- "MAXNET"

med_algo_order <- c("GLM", "MAXNET", "RF", "XGBOOST", "GAM")
med_algos <- med_algo_order[med_algo_order %in% med_algos]
if (!length(med_algos)) med_algos <- c("GLM", "MAXNET")

vi_tables <- function() {
  p <- vi[vi$fold == "mean_across_folds" & vi$importance_metric == "biomod2_var_imp", ]
  p <- p[order(p$source, p$species, p$model, -p$value), ]
  chunks <- character()
  combos <- unique(p[, c("source", "species", "model")])
  for (i in seq_len(nrow(combos))) {
    src <- combos$source[i]
    sp <- combos$species[i]
    mod <- combos$model[i]
    sub <- p[p$source == src & p$species == sp & p$model == mod, ]
    sp_em <- paste0("<em>", sp, "</em>")
    label <- sprintf("%s · %s · %s", toupper(src), mod, sp_em)
    chunks <- c(
      chunks,
      sprintf("<h3>%s</h3>\n<table>\n  <tr><th>Rank</th><th>Variable</th><th>biomod2 var.imp (mean folds)</th></tr>", label)
    )
    for (j in seq_len(nrow(sub))) {
      chunks <- c(
        chunks,
        sprintf(
          "  <tr><td>%d</td><td><code>%s</code></td><td>%.4f</td></tr>",
          j, sub$variable[j], sub$value[j]
        )
      )
    }
    chunks <- c(chunks, "</table>")
  }
  list(html = paste(chunks, collapse = "\n"), pooled = nrow(p), n_vi = nrow(vi))
}

fold_block <- function(path, cols) {
  if (!file.exists(path)) return(list(rows = list(), header = c("Fold")))
  d <- read.csv(path, stringsAsFactors = FALSE)
  d$validation <- suppressWarnings(as.numeric(d$validation))
  d <- d[!is.na(d$validation), ]
  d$fold <- as.integer(sub("RUN", "", d$run))
  header <- c("Fold")
  for (col in cols) {
    algo <- col[[1]]
    met <- col[[2]]
    header <- c(header, sprintf("%s %s", algo, met))
  }
  rows <- list()
  for (f in 1:5) {
    row <- c(f)
    for (col in cols) {
      algo <- col[[1]]
      met <- col[[2]]
      hit <- d[d$fold == f & d$algo == algo & d$metric.eval == met, ]
      row <- c(row, if (nrow(hit)) sprintf("%.3f", hit$validation[1]) else "—")
    }
    rows[[length(rows) + 1]] <- row
  }
  mean_row <- c("Mean")
  for (col in cols) {
    algo <- col[[1]]
    met <- col[[2]]
    vals <- d[d$algo == algo & d$metric.eval == met, "validation"]
    mean_row <- c(mean_row, if (length(vals) >= 1) sprintf("%.3f", mean(vals)) else "—")
  }
  rows[[length(rows) + 1]] <- mean_row
  list(rows = rows, header = header)
}

fmt_table <- function(block) {
  hdr <- paste0("<tr>", paste0("<th>", block$header, "</th>", collapse = ""), "</tr>")
  body <- vapply(
    block$rows,
    function(r) {
      cls <- if (r[1] == "Mean") ' class="mean"' else ""
      paste0("<tr", cls, ">", paste0("<td>", r, "</td>", collapse = ""), "</tr>")
    },
    character(1)
  )
  paste0("<table>\n", hdr, "\n", paste(body, collapse = "\n"), "\n</table>")
}

gbif_cols <- unlist(
  lapply(gbif_algos, function(a) list(c(a, "BOYCE"), c(a, "ROC"))),
  recursive = FALSE
)
med_cols <- unlist(
  lapply(med_algos, function(a) list(c(a, "TSS"), c(a, "ROC"))),
  recursive = FALSE
)

species_list <- c("Boops boops", "Sparus aurata", "Mullus surmuletus")
sp_ids <- c("Boops.boops", "Sparus.aurata", "Mullus.surmuletus")

vi_out <- vi_tables()

gbif_models_txt <- paste(gbif_algos, collapse = " + ")
med_models_txt <- paste(med_algos, collapse = " + ")
if (!"XGBOOST" %in% gbif_algos) {
  gbif_note <- " (XGBOOST omitted on presence-only path by design.)"
} else {
  gbif_note <- ""
}

methods_extra <- if (extra_models) {
  sprintf(
    "<li><strong>Models (extra):</strong> GBIF — %s%s; MEDITS — %s. Enabled when <code>SPATIAL_CV_EXTRA_MODELS=TRUE</code>.</li>",
    gbif_models_txt, gbif_note, med_models_txt
  )
} else {
  "<li><strong>Models:</strong> GBIF — MAXNET only; MEDITS — GLM + MAXNET.</li>"
}

result_sections <- character()
for (i in seq_along(species_list)) {
  sp <- species_list[i]
  sid <- sp_ids[i]
  sp_em <- paste0("<em>", sp, "</em>")
  path <- file.path(reports_dir, sprintf("spatial_cv_gbif_%s_per_fold.csv", sid))
  result_sections <- c(
    result_sections,
    sprintf("<h3>GBIF · %s</h3>", sp_em),
    fmt_table(fold_block(path, gbif_cols))
  )
}
for (i in seq_along(species_list)) {
  sp <- species_list[i]
  sid <- sp_ids[i]
  sp_em <- paste0("<em>", sp, "</em>")
  path <- file.path(reports_dir, sprintf("spatial_cv_medits_%s_per_fold.csv", sid))
  result_sections <- c(
    result_sections,
    sprintf("<h3>MEDITS · %s</h3>", sp_em),
    fmt_table(fold_block(path, med_cols))
  )
}

n_ok <- length(grep("Finished. OK:", readLines(file.path(reports_dir, "spatial_cv_sdm_run.log")), value = TRUE))
last_ok <- tail(grep("Finished. OK:", readLines(file.path(reports_dir, "spatial_cv_sdm_run.log")), value = TRUE), 1)

parts <- c(
  '<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>Spatial block CV — SDM summary</title>
<style>
  :root { font-family: "Segoe UI", system-ui, sans-serif; font-size: 10pt; line-height: 1.35; color: #1a1a1a; }
  body { max-width: 52rem; margin: 1rem auto; padding: 0 0.75rem; }
  h1 { font-size: 1.15rem; font-weight: 600; margin: 0 0 0.35rem; border-bottom: 1px solid #ccc; padding-bottom: 0.25rem; }
  h2 { font-size: 0.95rem; margin: 0.75rem 0 0.25rem; font-weight: 600; }
  h3 { font-size: 0.88rem; margin: 0.5rem 0 0.15rem; font-weight: 600; }
  p, ul { margin: 0.25rem 0; }
  ul { padding-left: 1.2rem; }
  table { width: 100%; border-collapse: collapse; margin: 0.35rem 0 0.5rem; font-size: 9pt; }
  th, td { border: 1px solid #bbb; padding: 0.15rem 0.35rem; text-align: right; }
  th { background: #f0f0f0; text-align: center; font-weight: 600; }
  td:first-child, th:first-child { text-align: left; }
  tr.mean td { font-weight: 600; background: #f8f8f8; }
  .meta { font-size: 8.5pt; color: #444; margin-bottom: 0.5rem; }
  figure { margin: 0.5rem 0; }
  figure img { max-width: 100%; height: auto; display: block; border: 1px solid #ccc; }
  figcaption { font-size: 8.5pt; color: #444; margin-top: 0.2rem; }
  @media print { body { margin: 0; max-width: none; } h2 { break-after: avoid; } table { break-inside: avoid; } figure { break-inside: avoid; } }
</style>
</head>
<body>

<h1>Spatial block cross-validation — species distribution models</h1>',
  sprintf(
    "<p class=\"meta\">Master's thesis &middot; Mediterranean fishes &middot; Reports updated <strong>%s</strong> &middot; Env stack: <strong>7/7</strong> CMEMS + GEBCO layers (<code>data/env/sdm_env_stack.tif</code>) &middot; Algorithms in CSV: GBIF [%s]; MEDITS [%s]</p>",
    run_ts, paste(gbif_algos, collapse = ", "), paste(med_algos, collapse = ", ")
  ),
  '
<h2>1. Data</h2>
<ul>
  <li><strong>Species:</strong> <em>Boops boops</em>, <em>Sparus aurata</em>, <em>Mullus surmuletus</em>.</li>
  <li><strong>GBIF</strong> — presence-only (PO); pseudo-background from the env raster (block-matched <code>fold_id</code>), not confirmed absences.</li>
  <li><strong>MEDITS</strong> — presence–absence (PA) at haul locations: presences where the species was caught (<code>nbtot &gt; 0</code>), absences on valid demersal hauls without the species.</li>
  <li><strong>Extent:</strong> lon −6°–37°, lat 30°–46° (Mediterranean study bbox; <code>GBIF_LIMIT_TO_STUDY_BBOX = TRUE</code> in spatial CV runs).</li>
  <li><strong>Folds:</strong> k = 5, 100&nbsp;km blocks in EPSG:3035; one block→fold map per source.</li>
</ul>
<p>Counts below match the tables passed to biomod2 in <code>R/run_spatial_cv_sdm_gbif_medits.R</code> (presences/absences with non-missing <code>fold_id</code>).</p>
<table>
  <tr><th>Species</th><th>GBIF presences</th><th>GBIF pseudo-bg</th><th>MEDITS presences</th><th>MEDITS absences</th><th>MEDITS total (PA)</th></tr>
  <tr><td><em>Boops boops</em></td><td>8&nbsp;000<sup>†</sup></td><td>10&nbsp;000</td><td>11&nbsp;119</td><td>2&nbsp;428</td><td>13&nbsp;547</td></tr>
  <tr><td><em>Sparus aurata</em></td><td>6&nbsp;486</td><td>10&nbsp;000</td><td>484</td><td>684</td><td>1&nbsp;168</td></tr>
  <tr><td><em>Mullus surmuletus</em></td><td>5&nbsp;581</td><td>10&nbsp;000</td><td>7&nbsp;456</td><td>4&nbsp;852</td><td>12&nbsp;308</td></tr>
</table>
<p class="meta"><sup>†</sup> GBIF presences subsampled from in-bbox records with folds (<code>MAX_RECORDS = 8000</code>). MEDITS absences capped at <code>min(10&nbsp;000, max(2×presences, 500))</code> per species.</p>

<h2>2. Methods</h2>
<ul>
  <li><strong>Software:</strong> biomod2 v4 (R 4.3.2); <code>CV.strategy = user.defined</code> with <code>fold_id</code> 1–5.</li>',
  methods_extra,
  '
  <li><strong>Predictors:</strong> seven raster layers (see below); occurrence-record depth is <strong>not</strong> used as a predictor (<code>SDM_USE_OCCURRENCE_DEPTH = FALSE</code>).</li>
  <li><strong>Metrics:</strong> GBIF validation — BOYCE + ROC; MEDITS — TSS + ROC. Tables: fold hold-out <strong>validation</strong> scores.</li>
  <li><strong>Variable importance:</strong> biomod2 <code>var.import = 3</code>; CSV also includes MAXNET β and GLM deviance metrics per fold.</li>
</ul>

<h3>Environmental predictors</h3>
<p>Stack: <code>data/env/sdm_env_stack.tif</code> (CMEMS time-mean + GEBCO).</p>
<table>
  <tr><th>Code</th><th>Meaning</th><th>Source</th></tr>
  <tr><td><code>thetao</code></td><td>Sea water potential temperature, near surface (~0.5&nbsp;m), time-mean</td><td>CMEMS PHY_001_024</td></tr>
  <tr><td><code>tob</code></td><td>Bottom temperature (2D bottom field), time-mean</td><td>CMEMS PHY_001_024</td></tr>
  <tr><td><code>nppv</code></td><td>Net primary production (phytoplankton), time-mean</td><td>CMEMS BGC_001_028</td></tr>
  <tr><td><code>mlotst</code></td><td>Ocean mixed-layer thickness, time-mean</td><td>CMEMS PHY_001_024</td></tr>
  <tr><td><code>o2</code></td><td>Dissolved oxygen, surface-ish level, time-mean</td><td>CMEMS BGC_001_028</td></tr>
  <tr><td><code>gebco_bathy</code></td><td>Water depth below sea surface (bathymetry)</td><td>GEBCO</td></tr>
  <tr><td><code>gebco_slope</code></td><td>Seafloor slope derived from bathymetry</td><td>GEBCO (derived)</td></tr>
</table>

<h2>3. Spatial cross-validation folds</h2>
<p>Study extent: Mediterranean bbox (lon −6°–37°, lat 30°–46°). The sea is tiled into <strong>100&nbsp;km</strong> square blocks in <strong>EPSG:3035</strong>; each block is assigned to fold 1–5 once per data source. GBIF and MEDITS use <strong>separate</strong> block→fold maps.</p>
<figure>
  <img src="media/spatial_cv_folds_gbif.png" alt="GBIF spatial CV folds map" width="900">
  <figcaption><strong>GBIF</strong> — spatial blocks with presences/background; fold colors 1–5.</figcaption>
</figure>
<figure>
  <img src="media/spatial_cv_folds_medits.png" alt="MEDITS spatial CV folds map" width="900">
  <figcaption><strong>MEDITS</strong> — spatial blocks with haul presences/absences; fold colors 1–5.</figcaption>
</figure>

<h2>4. Results</h2>
<p>Per-fold validation from <code>outputs/reports/spatial_cv_*_per_fold.csv</code>.</p>',
  result_sections,
  '
<h2>5. Variable importance</h2>',
  sprintf(
    '<p>Mean across folds (<code>biomod2_var_imp</code>) from <code>outputs/reports/spatial_cv_variable_importance.csv</code> — %d pooled rows, %d predictors. Full export: %d rows (per-fold + pooled; biomod2 + algorithm-specific metrics).</p>',
    vi_out$pooled, length(unique(vi$variable)), vi_out$n_vi
  ),
  vi_out$html,
  sprintf(
    '<h2>6. Notes</h2>
<ul>
  <li><strong>Run log:</strong> <code>spatial_cv_sdm_run.log</code> — latest: <code>%s</code> with <code>SPATIAL_CV_EXTRA_MODELS=TRUE</code> (env or R option).</li>
  <li><strong>GBIF PO path:</strong> XGBOOST is not fitted on presence-only runs (MAXNET + RF + GAM only; see <code>spatial_cv_models()</code>).</li>
  <li><strong>MEDITS PA path:</strong> GLM + MAXNET + RF + XGBOOST + GAM when extra models are enabled and packages are installed.</li>
</ul>

</body>
</html>',
    if (length(last_ok)) last_ok else "see spatial_cv_sdm_run.log"
  )
)

html <- paste(parts, collapse = "\n")
out_path <- file.path(reports_dir, "spatial-cv-sdm-summary.html")
writeLines(html, out_path, useBytes = FALSE)
message("Wrote ", out_path)