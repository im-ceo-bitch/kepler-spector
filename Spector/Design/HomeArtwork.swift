import SwiftUI
import UIKit
import Combine

/// A single atlas is decoded once during the splash. The six CGImage regions
/// have a two-pixel inset to protect against interpolation across tile edges.
/// No bitmap manipulation happens inside a SwiftUI layout or scroll callback.
@MainActor
final class HomeArtwork: ObservableObject {
    @Published private(set) var navigator: UIImage?
    @Published private(set) var images: [HomeCategory: UIImage] = [:]

    func load() async {
        guard images.isEmpty else { return }
        let worker = Task.detached(priority: .userInitiated) {
            let arrow = UIImage(named: "SpectorNavigator")
            return (Self.decode(), arrow?.preparingForDisplay() ?? arrow)
        }
        let decoded = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        if !Task.isCancelled { navigator = decoded.1; images = decoded.0 }
    }

    nonisolated static func decode() -> [HomeCategory: UIImage] {
        guard let atlas = UIImage(named: "SpectorHomeAtlas")?.cgImage else { return [:] }
        let w = CGFloat(atlas.width) / 2, h = CGFloat(atlas.height) / 3
        var output: [HomeCategory: UIImage] = [:]
        for item in HomeCategory.allCases {
            if Task.isCancelled { break }
            let bounds = CGRect(x: (CGFloat(item.column) * w).rounded() + 2,
                                y: (CGFloat(item.row) * h).rounded() + 2,
                                width: w.rounded(.down) - 4, height: h.rounded(.down) - 4)
            guard let tile = atlas.cropping(to: bounds) else { continue }
            let image = UIImage(cgImage: tile, scale: 3, orientation: .up)
            output[item] = image.preparingForDisplay() ?? image
        }
        return output
    }
}

extension HomeCategory {
    var baseColor: Color {
        switch self {
        case .comfort: return Color(red: 0.03, green: 0.17, blue: 0.30)
        case .business: return Color(red: 0.18, green: 0.07, blue: 0.26)
        case .xl: return Color(red: 0.02, green: 0.24, blue: 0.23)
        case .airport: return Color(red: 0.22, green: 0.20, blue: 0.34)
        case .standard: return Color(red: 0.16, green: 0.19, blue: 0.24)
        case .electric: return Color(red: 0.03, green: 0.23, blue: 0.30)
        }
    }
}

/// The navigation source and its destination use the same category identity.
/// Older releases and Reduce Motion keep the ordinary system presentation.
extension View {
    @ViewBuilder func homeSource(_ category: HomeCategory, in namespace: Namespace.ID, reduced: Bool) -> some View {
        if #available(iOS 18.0, *), !reduced {
            self.matchedTransitionSource(id: category, in: namespace)
        } else { self }
    }

    @ViewBuilder func homeZoom(_ category: HomeCategory?, in namespace: Namespace.ID, reduced: Bool) -> some View {
        if #available(iOS 18.0, *), !reduced, let category {
            self.navigationTransition(.zoom(sourceID: category, in: namespace))
        } else { self }
    }
}

/// Separate identity from .airport, which still opens the airport picker.
private enum NavigatorSource: Hashable { case tile }

extension View {
    @ViewBuilder func navigatorSource(in space: Namespace.ID, reduced: Bool) -> some View {
        if #available(iOS 18.0, *), !reduced {
            self.matchedTransitionSource(id: NavigatorSource.tile, in: space)
        } else { self }
    }

    @ViewBuilder func navigatorZoom(in space: Namespace.ID, enabled: Bool) -> some View {
        if #available(iOS 18.0, *), enabled {
            self.navigationTransition(.zoom(sourceID: NavigatorSource.tile, in: space))
        } else { self }
    }
}
