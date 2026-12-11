-- Cuts US food and drink places from an Overture release into one Parquet file.
-- Run by cut-states.ps1, which replaces __RELEASE__ and __OUT__.
-- Only Overture's own data: nothing else is read or joined (the published files must stay
-- Overture-only; see foodie-notes-data's README).
INSTALL spatial; INSTALL httpfs; LOAD spatial; LOAD httpfs;
SET s3_region = 'us-west-2';
COPY (
  SELECT
    id,
    names.primary AS name,
    ST_Y(geometry) AS lat,
    ST_X(geometry) AS lng,
    addresses[1].freeform AS address,
    addresses[1].locality AS locality,
    -- Mostly "US-CA", sometimes "CA": kept as "CA".
    regexp_replace(upper(addresses[1].region), '^US-', '') AS region,
    addresses[1].postcode AS postcode,
    confidence,
    -- Which source each record came from decides its licence (CDLA, Apache 2.0, CC0).
    array_to_string(list_distinct(list_transform(sources, lambda s: s.dataset)), ',') AS sources,
    -- Overture's own category ("ramen_restaurant", "winery", "cafeteria"): the app leaves places that
    -- aren't somewhere to eat off its map.
    taxonomy.primary AS category,
    -- Places Overture marks closed are kept apart (the closed table): the app hides OpenStreetMap's
    -- places that match one, and never shows them itself.
    coalesce(operating_status, 'open') <> 'open' AS closed
  FROM read_parquet('s3://overturemaps-us-west-2/release/__RELEASE__/theme=places/type=place/*', hive_partitioning = 1)
  WHERE taxonomy.hierarchy[1] = 'food_and_drink'
    AND names.primary IS NOT NULL
    AND coalesce(addresses[1].country, 'US') = 'US'
    AND ((bbox.xmin BETWEEN -125.0 AND -66.9 AND bbox.ymin BETWEEN 24.4 AND 49.4)    -- lower 48
      OR (bbox.xmin BETWEEN -170.0 AND -129.0 AND bbox.ymin BETWEEN 51.0 AND 71.5)   -- Alaska
      OR (bbox.xmin BETWEEN -160.5 AND -154.5 AND bbox.ymin BETWEEN 18.8 AND 22.4))  -- Hawaii
  ORDER BY region, round(lat, 1), round(lng, 1)
) TO '__OUT__' (FORMAT PARQUET, COMPRESSION zstd);
