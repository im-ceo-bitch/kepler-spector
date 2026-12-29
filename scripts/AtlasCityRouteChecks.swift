import Foundation

/// Report the planner's unmodified output to an independent graph reader.
/// Inputs are fixed public scenes, never the user's search history or location.
@main
enum AtlasCityRouteChecks {
    private struct Record: Encodable {
        let region, origin, destination, mode: String
        let from, to: GeoPoint
        let path: [GeoPoint]
        let metres, seconds, startOffset, endOffset: Double
    }

    private static func metres(_ a: GeoPoint, _ b: GeoPoint) -> Double {
        let east = (b.longitude - a.longitude) * cos((a.latitude + b.latitude) * .pi / 360)
        return hypot(east, b.latitude - a.latitude) * 111_195
    }

    private static func check(_ plan: AtlasRoutePlan, in city: AtlasCatalog.Region, from a: GeoPoint, to b: GeoPoint) {
        precondition(plan.path.count > 10 && plan.path.allSatisfy(city.contains))
        precondition(abs(metres(plan.path.first!, a) - plan.startOffset) < 0.02)
        precondition(abs(metres(plan.path.last!, b) - plan.endOffset) < 0.02)
        precondition((0...80).contains(plan.startOffset) && (0...80).contains(plan.endOffset))
        let length = zip(plan.path, plan.path.dropFirst()).reduce(0.0) { $0 + metres($1.0, $1.1) }
        precondition(abs(length - plan.metres) < 0.01 * plan.metres && plan.seconds > 0)
    }

    static func main() async throws {
        let args = CommandLine.arguments
        let car = args.dropFirst(4).first == "car"
        let catalog = try AtlasCatalog(root: URL(fileURLWithPath: args[1], isDirectory: true))
        let planner = AtlasRouting(directory: URL(fileURLWithPath: args[2], isDirectory: true))
        var records = [Record]()
        var stops: [String: (String, GeoPoint)] = [:]
        for scene in catalog.display.scenes where scene.center.count == 2 {
            stops[scene.id] = (scene.region, GeoPoint(latitude: scene.center[1], longitude: scene.center[0]))
        }
        // Separate cases. Never substitute a door for the house or a town marker
        // for the downtown camera. The verifier checks both settlement indexes.
        stops["entrance"] = ("uz-tashkent", GeoPoint(latitude: 41.2415535, longitude: 69.3619801))
        stops["riyadh-city"] = ("sa-riyadh-ruh", GeoPoint(latitude: 24.638916, longitude: 46.7160104))
        stops["diriyah"] = ("sa-riyadh-ruh", GeoPoint(latitude: 24.7483029, longitude: 46.5717678))
        for (start, end) in [("riyadh", "ruh"), ("riyadh-city", "diriyah"),
                             ("tashkent", "house"), ("tashkent", "entrance")] {
            guard let (region, center) = stops[start], let (second, target) = stops[end], second == region,
                  let city = catalog.regions.first(where: { $0.id == region }) else { throw AtlasFailure.catalog }
            for (origin, destination, a, b) in [(start, end, center, target), (end, start, target, center)] {
                func calculate(_ priority: AtlasRoutePriority) async throws -> AtlasRoutePlan {
                    if car {
                        let (result, policy) = try await planner.carPlan(region: city, from: a, to: b, priority: priority)
                        precondition(result.source == .localCar && result.segments.allSatisfy { policy.allows($0.edge) })
                        precondition(abs(result.segments.reduce(0) { $0 + $1.seconds } - result.seconds) < 0.01)
                        return result
                    }
                    return try await planner.plan(region: city, from: a, to: b, priority: priority)
                }
                let fastest = try await calculate(.time)
                let shortest = try await calculate(.distance)
                precondition(shortest.metres <= fastest.metres + 0.001)
                for (mode, result) in [("time", fastest), ("distance", shortest)] {
                    check(result, in: city, from: a, to: b)
                    records.append(Record(region: city.id, origin: origin, destination: destination, mode: mode,
                                          from: a, to: b, path: result.path, metres: result.metres, seconds: result.seconds,
                                          startOffset: result.startOffset, endOffset: result.endOffset))
                }
            }
        }
        try JSONEncoder().encode(records).write(to: URL(fileURLWithPath: args[3]), options: .atomic)
    }
}
