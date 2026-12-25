import Foundation
import MapKit
import UIKit

/// Offscreen dark segment map for the Mi Band 10 display.
@MainActor
enum MapFrameRenderer {
    enum Layout {
        /// Between the two cards of the map page, 212 x 260.
        case portrait
        /// Turned a quarter, 212 x 240.
        case landscape
    }

    /// Same as ACCENT in band-app/scripts/make_assets.py.
    private static let accent = UIColor(red: 125/255, green: 181/255, blue: 168/255, alpha: 1)
    private static let light = UIColor(red: 228/255, green: 231/255, blue: 232/255, alpha: 1)
    private static let red = UIColor(red: 226/255, green: 62/255, blue: 54/255, alpha: 1)

    /// Renders the dark segment map in the size `layout` needs.
    static func renderDarkSegmentMap(
        center: CLLocationCoordinate2D,
        headingDegrees: CLLocationDirection,
        route: NavRoute?,
        layout: Layout = .portrait,
        jpegQuality: CGFloat = 0.36
    ) async -> Data? {
        let landscape = layout == .landscape
        let drawSize: CGSize
        let riderY: CGFloat
        let cameraDistance: CLLocationDistance
        switch layout {
        case .portrait: (drawSize, riderY, cameraDistance) = (CGSize(width: 212, height: 260), 184, 480)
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
                UIColor.black.withAlphaComponent(0.2).setFill()
                cg.fill(rect)
                if let poly = route?.polyline, poly.pointCount >= 2 {
                    let pts = poly.points()
                    let path = UIBezierPath()
                    for i in 0..<poly.pointCount {
                        let p = snapshot.point(for: pts[i].coordinate)
                        if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                    }
                    stroke(path, in: cg, width: 9)
                }
            } else {
                UIColor.black.setFill()
                cg.fill(rect)
            }
            fade(cg, drawSize)
            drawRedDot(cg, at: puck, showsHeading: true)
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

    /// The whole route, north up, with the rider and the destination: 212 x 280.
    static func renderOverview(route: NavRoute, rider: CLLocationCoordinate2D, jpegQuality: CGFloat = 0.36) async -> Data? {
        let line = route.polyline
        guard line.pointCount >= 2 else { return nil }
        let size = CGSize(width: 212, height: 280)
        let me = MKMapPoint(rider)
        let bounds = line.boundingMapRect.union(MKMapRect(x: me.x, y: me.y, width: 0, height: 0))
        // Room for the pin and the cards above and below; never closer than a few blocks.
        let least = 300 * MKMapPointsPerMeterAtLatitude(rider.latitude)
        let dx = max(bounds.width * 0.16, (least - bounds.width) / 2)
        let dy = max(bounds.height * 0.45, (least - bounds.height) / 2)
        let options = MKMapSnapshotter.Options()
        options.size = size
        options.scale = 1.0
        options.mapType = .mutedStandard
        options.showsBuildings = false
        options.traitCollection = UITraitCollection(userInterfaceStyle: .dark)
        options.mapRect = bounds.insetBy(dx: -dx, dy: -dy)

        let snapshot: MKMapSnapshotter.Snapshot? = await withCheckedContinuation { cont in
            MKMapSnapshotter(options: options).start { snap, _ in cont.resume(returning: snap) }
        }
        guard let snapshot else { return nil }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            snapshot.image.draw(in: CGRect(origin: .zero, size: size))
            UIColor.black.withAlphaComponent(0.2).setFill()
            cg.fill(CGRect(origin: .zero, size: size))
            let points = line.points()
            let path = UIBezierPath()
            for i in 0..<line.pointCount {
                let p = snapshot.point(for: points[i].coordinate)
                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            stroke(path, in: cg, width: 7)
            fade(cg, size)
            drawPin(cg, at: snapshot.point(for: points[line.pointCount - 1].coordinate))
            drawRedDot(cg, at: snapshot.point(for: rider), showsHeading: false)
        }
        return image.jpegData(compressionQuality: jpegQuality)
    }

    private static func stroke(_ path: UIBezierPath, in cg: CGContext, width: CGFloat) {
        cg.setLineJoin(.round)
        cg.setLineCap(.round)
        for (color, width) in [(UIColor.black, width + 6), (accent, width)] {
            cg.setStrokeColor(color.cgColor)
            cg.setLineWidth(width)
            cg.addPath(path.cgPath); cg.strokePath()
        }
    }

    /// Into the black screen above and below, under the cards.
    private static func fade(_ cg: CGContext, _ size: CGSize) {
        let colors = [UIColor.black.cgColor, UIColor.black.withAlphaComponent(0).cgColor] as CFArray
        guard let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) else { return }
        cg.drawLinearGradient(grad, start: .zero, end: CGPoint(x: 0, y: 26), options: [])
        cg.drawLinearGradient(grad, start: CGPoint(x: 0, y: size.height), end: CGPoint(x: 0, y: size.height - 26), options: [])
    }

    private static func drawPin(_ cg: CGContext, at tip: CGPoint) {
        let center = CGPoint(x: tip.x, y: tip.y - 25)
        let pin = UIBezierPath(arcCenter: center, radius: 14, startAngle: .pi * 0.85, endAngle: .pi * 0.15, clockwise: true)
        pin.addLine(to: tip)
        pin.close()
        cg.setFillColor(light.cgColor)
        cg.addPath(pin.cgPath); cg.fillPath()
        cg.setFillColor(UIColor.black.cgColor)
        cg.fillEllipse(in: CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10))
    }

    /// Where the rider is. On the heading-up map a cone shows the way ahead.
    private static func drawRedDot(_ cg: CGContext, at p: CGPoint, showsHeading: Bool) {
        if showsHeading {
            cg.setFillColor(red.withAlphaComponent(0.32).cgColor)
            cg.move(to: p)
            cg.addArc(center: p, radius: 50, startAngle: -.pi * 0.65, endAngle: -.pi * 0.35, clockwise: false)
            cg.closePath()
            cg.fillPath()
        }
        for (color, radius) in [(UIColor.black, CGFloat(15)), (light, CGFloat(13)), (red, CGFloat(9.5))] {
            cg.setFillColor(color.cgColor)
            cg.fillEllipse(in: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
        }
    }
}
