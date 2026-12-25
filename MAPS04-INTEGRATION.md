# Spector Maps MAPS-04 iOS overlay
Apply this ZIP to kepler-spector. Existing .github workflows are unchanged.
Versioned styles day/night, Arabic/English, exact asset host and SHA path, OSM + Overture attribution, viewport restored on style switch.
Includes XCTest for asset pinning and dark styles. Builds on the latest supplied iOS repository; this Linux environment cannot run Xcode or iPhone TestFlight. Run existing iOS CI and physical device tests before presentation.
Requires matching MAPS04 backend and real data pack. Legacy releases without local assets and dark URLs remain supported.
