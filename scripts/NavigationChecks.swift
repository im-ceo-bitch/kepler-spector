import Foundation

@main
struct NavigationChecks {
    static func main() throws {
        let inputs = CommandLine.arguments
        let catalog = try AtlasCatalog(root: URL(fileURLWithPath: inputs[1], isDirectory: true))
        let url = URL(fileURLWithPath: inputs[2])
        let payload = try Data(contentsOf: url)
        func rejects(_ block: () throws -> Void) {
            do { try block(); preconditionFailure("Unexpected success") } catch { }
        }
        for region in catalog.regions {
            if region.overview {
                rejects { _ = try NavigationReplay.read(payload, region: region) }
                rejects { _ = try FieldJournal(consent: true, region: region, at: Date(), build: "test", language: "ru") }
                continue
            }
            let clips = try NavigationReplay.load(region: region, from: url)
            var total = 0
            var spoken = 0
            var switches = 0
            for clip in clips {
                precondition(clip.graph_sha256 == region.graph_sha256 && clip.region == region.id)
                var last = 0
                for (i, frame) in clip.frames.enumerated() {
                    total += 1
                    if last != frame.route { switches += 1; last = frame.route }
                    if clip.preview(at: i) != nil {
                        precondition(frame.state.permitsPreview && frame.matched != nil)
                        spoken += 1
                    }
                }
                precondition(clip.preview(at: -1) == nil && clip.preview(at: clip.frames.count) == nil)
            }
            let badGraph = String(decoding: payload, as: UTF8.self)
                .replacingOccurrences(of: region.graph_sha256!, with: String(repeating: "0", count: 64))
            rejects { _ = try NavigationReplay.read(Data(badGraph.utf8), region: region) }
            rejects { _ = try NavigationReplay.read(Data(payload.prefix(8)), region: region) }
            print(region.id, "scenarios", clips.count, "frames", total, "eligible preview", spoken, "route changes", switches)
            let start = Date(timeIntervalSince1970: 10000)
            rejects { _ = try FieldJournal(consent: false, region: region, at: start, build: "test", language: "ru") }
            var log = try FieldJournal(consent: true, region: region, at: start, build: "test", language: "ru")
            precondition(!log.header.isCurrent(at: start.addingTimeInterval(86400)))
            precondition(!log.header.isCurrent(at: start.addingTimeInterval(-1)))
            func sample(_ seconds: Double) -> FieldJournal.Observation {
                let stamp = start.addingTimeInterval(seconds)
                return .init(point: region.anchor, sourceUTC: stamp, received: start.addingTimeInterval(20),
                             reducedPrecision: false, simulated: true, accessory: nil, horizontal: 6, vertical: -1,
                             altitude: 110, course: -1, courseAccuracy: -1, speed: -1, speedAccuracy: 0)
            }
            rejects { _ = try log.append(.pause, received: start, ms: 0) }
            _ = try log.append(.start, received: start, ms: 0)
            rejects { _ = try log.append(.sample, received: start, ms: 1, observation: sample(-1)) }
            let saved = try log.append(.sample, received: start.addingTimeInterval(20), ms: 20000, observation: sample(1))
            precondition(saved.observation?.stale == true && saved.observation?.course_deg == nil)
            precondition(saved.observation?.speed_mps == nil && saved.observation?.speedAccuracy_mps == nil)
            precondition(saved.observation?.altitude_m == nil && saved.sequence == 1)
            let bytes = try JSONEncoder().encode(saved)
            let restored = try JSONDecoder().decode(FieldJournal.Record.self, from: bytes)
            precondition(restored.observation?.point == region.anchor)
            rejects { _ = try log.append(.sample, received: start.addingTimeInterval(21), ms: 21000, observation: sample(1)) }
            rejects { _ = try log.append(.pause, received: start, ms: 1000) }
            _ = try log.append(.inactive, received: start.addingTimeInterval(21), ms: 21000)
            rejects { _ = try log.append(.sample, received: start.addingTimeInterval(22), ms: 22000, observation: sample(22)) }
            _ = try log.append(.resume, received: start.addingTimeInterval(23), ms: 23000)
            rejects { _ = try log.append(.sample, received: start.addingTimeInterval(24), ms: 24000, observation: sample(22)) }
            _ = try log.append(.sample, received: start.addingTimeInterval(24), ms: 24000, observation: sample(24))
            let last = try log.append(.sample, received: start.addingTimeInterval(3600), ms: 3600000, observation: sample(3600))
            precondition(last.event == .limit && last.observation == nil && log.mode == .ended && log.samples == 2)
            rejects { _ = try log.append(.resume, received: start.addingTimeInterval(3601), ms: 3601000) }
            print(region.id, "consent, expiry, precision, clock, resume, cap and journal roundtrip PASS")
        }
    }
}
