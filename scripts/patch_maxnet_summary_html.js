const fs = require("fs");
const path = require("path");

const root = path.resolve(__dirname, "..");
const htmlPath = path.join(root, "outputs", "reports", "spatial-cv-sdm-summary.html");

function readCsv(file) {
  const text = fs.readFileSync(file, "utf8").trim();
  const lines = text.split(/\r?\n/);
  const headers = splitCsv(lines[0]);
  return lines.slice(1).map((line) => {
    const cells = splitCsv(line);
    const row = {};
    headers.forEach((h, i) => {
      const raw = cells[i];
      const num = Number(raw);
      row[h] = raw !== "" && Number.isFinite(num) && !/^0\d/.test(raw) ? num : raw;
    });
    return row;
  });
}

function splitCsv(line) {
  const out = [];
  let cur = "";
  let quoted = false;
  for (let i = 0; i < line.length; i++) {
    const ch = line[i];
    if (ch === '"') {
      quoted = !quoted;
    } else if (ch === "," && !quoted) {
      out.push(cur);
      cur = "";
    } else {
      cur += ch;
    }
  }
  out.push(cur);
  return out;
}

const influence = readCsv(path.join(root, "outputs", "reports", "maxnet_cross_species_influence.csv"));
const response = readCsv(path.join(root, "outputs", "reports", "maxnet_cross_species_response.csv"));
const meta = readCsv(path.join(root, "outputs", "reports", "maxnet_cross_species_meta.csv"));
const note = [
  "Influence is the mean spatial-CV MAXNET permutation importance, averaged within each species and then across species.",
  "How a variable acts is the MAXNET response: predicted suitability as that variable moves across its study-range values while the other variables stay at the median.",
  "Response uses the saved combined-Med MAXNET models, or the spatial-CV MAXNET models when the combined fit has no MAXNET model.",
  "Correlation is Pearson r among the seven predictors on the Mediterranean study-range raster.",
].join(" ");

let html = fs.readFileSync(htmlPath, "utf8");
const jsonMatch = html.match(/<script type="application\/json" id="cv-data">([\s\S]*?)<\/script>/);
if (!jsonMatch) throw new Error("missing cv-data");
const data = JSON.parse(jsonMatch[1]);
data.maxnet_summary = { available: true, influence, response, meta, note };
html = html.replace(jsonMatch[1], JSON.stringify(data));

const section = `<section id="panel-maxnet-summary">
  <h2>MaxEnt summary across fitted species</h2>
  <p class="meta" id="maxnet-summary-note"></p>
  <div id="maxnet-summary-body"></div>
</section>
`;
if (!html.includes('id="panel-maxnet-summary"')) {
  html = html.replace('<section id="panel-cross-species">', section + '<section id="panel-cross-species">');
}

const renderFn = `function maxnetLabel(v) {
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
    html += "<tr><td>" + maxnetLabel(row.variable) + "</td><td>" + fmt(row.n_species) + "</td><td>" + fmtScore(row.mean_importance) + "</td><td>" + fmtScore(row.median_importance) + "</td><td>" + fmt(row.n_top) + " (" + fmtShare(row.top_share) + ")</td></tr>";
  });
  html += "</table><h3>How those variables act</h3><table><tr><th>Variable</th><th>Species</th><th>Most common response</th><th>Rises</th><th>Falls</th><th>Peaks</th><th>Flat</th></tr>";
  rsp.forEach(row => {
    html += "<tr><td>" + maxnetLabel(row.variable) + "</td><td>" + fmt(row.n_species) + "</td><td>" + row.main_response + " (" + fmt(row.n_main) + ")</td><td>" + fmt(row.n_rises) + "</td><td>" + fmt(row.n_falls) + "</td><td>" + fmt(row.n_peaks) + "</td><td>" + fmt(row.n_flat) + "</td></tr>";
  });
  html += "</table><h3>Predictor correlations</h3>";
  const ec = DATA.env_correlation;
  if (!ec) {
    html += "<p class=\\"meta\\">Correlation table is not available.</p>";
  } else {
    html += "<table><tr><th></th>";
    ec.variables.forEach(v => { html += "<th><code>" + v + "</code></th>"; });
    html += "</tr>";
    ec.variables.forEach((rowName, i) => {
      html += "<tr><th><code>" + rowName + "</code></th>";
      const row = ec.matrix[i];
      ec.variables.forEach((_, j) => {
        const key = String(j);
        const v = row[key] !== undefined ? row[key] : row[j];
        html += "<td>" + Number(v).toFixed(3) + "</td>";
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
        if (Math.abs(r) >= 0.5) pairs.push(ec.variables[i] + " and " + ec.variables[j] + " (r = " + r.toFixed(3) + ")");
      }
    }
    html += pairs.length
      ? "<p>Pairs with |r| of at least 0.5: " + pairs.join("; ") + ".</p>"
      : "<p>No predictor pair has |r| of at least 0.5.</p>";
  }
  body.innerHTML = html;
}
`;

if (!html.includes("function renderMaxnetSummary()")) {
  html = html.replace("function renderCrossSpecies() {", renderFn + "function renderCrossSpecies() {");
}
if (!html.includes("renderMaxnetSummary();")) {
  html = html.replace("renderCrossSpecies();", "renderMaxnetSummary();\nrenderCrossSpecies();");
}

fs.writeFileSync(htmlPath, html);
const dests = [
  path.join(root, "..", "spatial-cv-sdm-summary.html"),
  "C:/Users/omerb/AppData/Local/Cursor/AgentStores/cursor_agent_stores/bc-90874986-9bef-494a-b3e6-b5cc1b9c7cc0/files/docs/spatial-cv-sdm-summary.html",
];
for (const dest of dests) {
  fs.copyFileSync(htmlPath, dest);
  console.log("copied", dest);
}
console.log("patched", htmlPath, "influence", influence.length, "response", response.length);
