import Foundation

/// Local taxi preview only. A passenger quote and confirmed stops must still
/// come from the operator. Retain one graph between edits, never a route.
actor PassengerLocalRoute {
    private var cached: (directory: URL, lease: AtlasPackLease?, planner: AtlasRouting)?

    func plan(catalog: AtlasCatalog, region: AtlasCatalog.Region,
              from pickup: AtlasStop, to destination: AtlasStop) async throws -> AtlasRoutePlan {
        try Task.checkCancellation()
        guard !region.overview, let graph = region.graph_sha256, catalog.regions.contains(region),
              pickup.regionID == region.id, destination.regionID == region.id,
              region.contains(pickup.point), region.contains(destination.point)
        else { throw AtlasRoutingError.outsideCoverage }
        guard AtlasRoutePlan.separation(pickup.point, destination.point) >= 15 else {
            throw AtlasRoutingError.noRoute
        }

        let directory = catalog.root.deletingLastPathComponent().appendingPathComponent("SpectorRouting", isDirectory: true)
        let lease = catalog.installed(region) ? catalog.pack : nil
        let planner: AtlasRouting
        if let cached, cached.directory == directory, cached.lease === lease {
            planner = cached.planner
        } else {
            planner = AtlasRouting(directory: directory, pack: lease)
            cached = (directory, lease, planner)
        }

        let route = try await planner.plan(region: region, from: pickup.point, to: destination.point)
        try Task.checkCancellation()
        guard route.source == .regional, route.graph == graph, route.connects(pickup.point, destination.point)
        else { throw AtlasRoutingError.noRoute }
        return route
    }
}
