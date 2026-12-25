import Foundation
import MapKit
import UIKit

/// Offscreen dark segment map for the Mi Band 10 display.
@MainActor
enum MapFrameRenderer {
    enum Layout {
        /// Small map under the turn, 212 x 190.
        case turn
        /// Mini map with the rider as a red dot, 212 x 350.
        case map
        /// Turned a quarter, 212 x 240.
        case landscape
    }

    /// Same as ACCENT in band-app/scripts/make_assets.py.
    private static let accent = UIColor(red: 125/255, green: 181/255, blue: 168/255, alpha: 1)

    /// Renders the dark segment map in the size `layout` needs.
    static func renderDarkSegmentMap(
        center: CLLocationCoordinate2D,
        headingDegrees: CLLocationDirection,
        route: NavRoute?,
        layout: Layout = .turn,
        jpegQuality: CGFloat = 0.36
    ) async -> Data? {
        let landscape = layout == .landscape
        let drawSize: CGSize
        let riderY: CGFloat
        let cameraDistance: CLLocationDistance
        switch layout {
        case .turn: (drawSize, riderY, cameraDistance) = (CGSize(width: 212, height: 190), 146, 320)
        case .map: (drawSize, riderY, cameraDistance) = (CGSize(width: 212, height: 350), 220, 560)
        case .landscape: (drawSize, riderY, cameraDistance) = (CGSize(width: 240, height: 212), 146, 389)
        }
        // The rider sits below the middle so more of the road ahead shows: render a taller
        // snapshot centred on the rider, then keep only its top `drawSize` part.
        let puck = CGPoint(x: drawSize.width / 2, y: riderY)
        let snapshotSize = CGSize(width: drawSize.width, height: puck.y * 2)
        let options = MKMapSnapshotter.Options()
        options.size = snapshotSize
        options.scale = 1.0
        options.mapType = .mutedStandard
        options.showsBuildings = false
        options.traitCollection = UITraitCollection(userInterfaceStyle: .dark)
        options.camera = MKMapCamera(
            lookingAtCenter: center,
            fromDistance: cameraDistance,
            pitch: 0,
            heading: headingDegrees
        )

        let snapshot: MKMapSnapshotter.Snapshot? = await withCheckedContinuation { cont in
            MKMapSnapshotter(options: options).start { snap, _ in
                cont.resume(returning: snap)
            }
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let baseImg = UIGraphicsImageRenderer(size: drawSize, format: format).image { ctx in
            let cg = ctx.cgContext
            let rect = CGRect(origin: .zero, size: drawSize)
            if let snapshot {
                snapshot.image.draw(in: CGRect(origin: .zero, size: snapshotSize))
                // Push the map back so the route stands out.
                UIColor.black.withAlphaComponent(layout == .map ? 0.2 : 0.4).setFill()
                cg.fill(rect)
                if let poly = route?.polyline, poly.pointCount >= 2 {
                    let pts = poly.points()
                    let path = UIBezierPath()
                    for i in 0..<poly.pointCount {
                        let p = snapshot.point(for: pts[i].coordinate)
                        if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                    }
                    path.lineJoinStyle = .round
                    path.lineCapStyle = .round
                    for (color, width) in [(UIColor.black, CGFloat(15)), (accent, CGFloat(9))] {
                        cg.setStrokeColor(color.cgColor)
                        cg.setLineWidth(width)
                        cg.addPath(path.cgPath); cg.strokePath()
                    }
                }
            } else {
                UIColor.black.setFill()
                cg.fill(rect)
            }
            // Fade into the black screen above and below.
            let colors = [UIColor.black.cgColor, UIColor.black.withAlphaComponent(0).cgColor] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                cg.drawLinearGradient(grad, start: .zero, end: CGPoint(x: 0, y: 36), options: [])
                cg.drawLinearGradient(grad, start: CGPoint(x: 0, y: drawSize.height), end: CGPoint(x: 0, y: drawSize.height - 30), options: [])
            }
            if layout == .map { drawRedDot(cg, at: puck) } else { drawRider(cg, at: puck) }
        }

        let finalImg: UIImage
        if landscape {
            let outSize = CGSize(width: drawSize.height, height: drawSize.width)
            finalImg = UIGraphicsImageRenderer(size: outSize, format: format).image { ctx in
                let cg = ctx.cgContext
                cg.translateBy(x: outSize.width / 2, y: outSize.height / 2)
                cg.rotate(by: .pi / 2)
                baseImg.draw(at: CGPoint(x: -drawSize.width / 2, y: -drawSize.height / 2))
            }
        } else {
            finalImg = baseImg
        }
        return finalImg.jpegData(compressionQuality: jpegQuality)
    }

    private static func drawRedDot(_ cg: CGContext, at p: CGPoint) {
        for (color, radius) in [(UIColor.black, CGFloat(14)),
                                (UIColor(red: 228/255, green: 231/255, blue: 232/255, alpha: 1), CGFloat(12)),
                                (UIColor(red: 226/255, green: 62/255, blue: 54/255, alpha: 1), CGFloat(9))] {
            cg.setFillColor(color.cgColor)
            cg.fillEllipse(in: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
        }
    }

    /// Rider marker. The map is heading-up, so it always points to the top.
    private static func drawRider(_ cg: CGContext, at p: CGPoint) {
        cg.move(to: CGPoint(x: p.x, y: p.y - 17))
        cg.addLine(to: CGPoint(x: p.x + 15, y: p.y + 14))
        cg.addLine(to: CGPoint(x: p.x, y: p.y + 7))
        cg.addLine(to: CGPoint(x: p.x - 15, y: p.y + 14))
        cg.closePath()
        cg.setLineJoin(.round)
        cg.setLineWidth(5)
        cg.setStrokeColor(UIColor.black.cgColor)
        cg.setFillColor(UIColor(red: 228/255, green: 231/255, blue: 232/255, alpha: 1).cgColor)
        cg.drawPath(using: .fillStroke)
    }
}
