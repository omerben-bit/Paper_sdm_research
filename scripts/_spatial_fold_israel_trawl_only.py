"""Compute spatial CV folds for Israel trawl day/night only."""
from _spatial_fold_counts import (  # noqa: E402
    K_FOLDS,
    PROCESSED,
    REPO_MEDIA,
    STORE_MEDIA,
    haul_bbox_with_padding,
    load_israel_trawl_haul_coords,
    load_israel_trawl_presences,
    process_source,
)

if __name__ == "__main__":
    day_extent = haul_bbox_with_padding(load_israel_trawl_haul_coords("israel_trawl_day"))
    process_source(
        load_israel_trawl_presences("israel_trawl_day"),
        "Israel trawl (day)",
        PROCESSED / "spatial_cv_folds_israel_trawl_day.csv",
        PROCESSED / "spatial_cv_blocks_israel_trawl_day.geojson",
        STORE_MEDIA / "spatial_cv_folds_israel_trawl_day.png",
        map_extent=day_extent,
        map_png_mirror=REPO_MEDIA / "spatial_cv_folds_israel_trawl_day.png",
    )
    night_extent = haul_bbox_with_padding(
        load_israel_trawl_haul_coords("israel_trawl_night")
    )
    process_source(
        load_israel_trawl_presences("israel_trawl_night"),
        "Israel trawl (night)",
        PROCESSED / "spatial_cv_folds_israel_trawl_night.csv",
        PROCESSED / "spatial_cv_blocks_israel_trawl_night.geojson",
        STORE_MEDIA / "spatial_cv_folds_israel_trawl_night.png",
        map_extent=night_extent,
        map_png_mirror=REPO_MEDIA / "spatial_cv_folds_israel_trawl_night.png",
    )
    print("Israel trawl folds OK (k=", K_FOLDS, ")")