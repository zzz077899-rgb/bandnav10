import MapKit
import UIKit

/// Draws the band's maps itself, from the route and OpenStreetMap roads.
///
/// Not with MKMapSnapshotter: that only delivers while the app is in the foreground, so with the
/// phone locked it never returned and the whole band stream stood still behind it.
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
    private static let land = UIColor(red: 21/255, green: 24/255, blue: 27/255, alpha: 1)
    private static let road = UIColor(red: 58/255, green: 65/255, blue: 73/255, alpha: 1)

    /// Turns map points into pixels.
    private struct Projection {
        let center: MKMapPoint
        /// Where `center` lands.
        let anchor: CGPoint
        let pixelsPerPoint: Double
        /// Compass direction that points up.
        let heading: CLLocationDirection

        func pixel(_ p: MKMapPoint) -> CGPoint {
            let dx = (p.x - center.x) * pixelsPerPoint, dy = (p.y - center.y) * pixelsPerPoint
            let a = heading * .pi / 180
            return CGPoint(x: anchor.x + dx * cos(a) + dy * sin(a), y: anchor.y - dx * sin(a) + dy * cos(a))
        }
    }

    /// The streets around the rider, heading up.
    static func renderSegment(
        center: CLLocationCoordinate2D,
        headingDegrees: CLLocationDirection,
        route: NavRoute?,
        roads: [MapRoad],
        layout: Layout = .portrait,
        jpegQuality: CGFloat = 0.5
    ) -> Data? {
        // The rider sits below the middle so more of the road ahead shows.
        let size = layout == .landscape ? CGSize(width: 240, height: 212) : CGSize(width: 212, height: 260)
        let rider = CGPoint(x: size.width / 2, y: layout == .landscape ? 146 : 184)
        // One pixel to a metre.
        let projection = Projection(
            center: MKMapPoint(center),
            anchor: rider,
            pixelsPerPoint: 1 / MKMapPointsPerMeterAtLatitude(center.latitude),
            heading: headingDegrees
        )
        let image = draw(size) { cg in
            drawRoads(roads, projection, size, in: cg, scale: 1)
            if let route { stroke(path(route.polyline, projection), in: cg, width: 10) }
            if layout == .portrait { fade(cg, size) }
            drawRedDot(cg, at: rider, showsHeading: true)
        }
        guard layout == .landscape else { return image.jpegData(compressionQuality: jpegQuality) }
        return draw(CGSize(width: size.height, height: size.width)) { cg in
            cg.translateBy(x: size.height / 2, y: size.width / 2)
            cg.rotate(by: .pi / 2)
            image.draw(at: CGPoint(x: -size.width / 2, y: -size.height / 2))
        }.jpegData(compressionQuality: jpegQuality)
    }

    /// The whole route, north up, with the rider and the destination: 212 x 280.
    static func renderOverview(route: NavRoute, roads: [MapRoad], rider: CLLocationCoordinate2D, jpegQuality: CGFloat = 0.5) -> Data? {
        let line = route.polyline
        guard line.pointCount >= 2 else { return nil }
        let size = CGSize(width: 212, height: 280)
        let me = MKMapPoint(rider)
        let bounds = line.boundingMapRect.union(MKMapRect(x: me.x, y: me.y, width: 0, height: 0))
        // Inside the sides, and clear of the cards above and below with room for the pin.
        let closest = 0.7 / MKMapPointsPerMeterAtLatitude(rider.latitude)
        let projection = Projection(
            center: MKMapPoint(x: bounds.midX, y: bounds.midY),
            anchor: CGPoint(x: size.width / 2, y: 166),
            pixelsPerPoint: min(closest, 160 / max(bounds.width, 1), 150 / max(bounds.height, 1)),
            heading: 0
        )
        return draw(size) { cg in
            drawRoads(roads.filter(\.isMajor), projection, size, in: cg, scale: 0.35)
            stroke(path(line, projection), in: cg, width: 7)
            fade(cg, size)
            drawPin(cg, at: projection.pixel(line.points()[line.pointCount - 1]))
            drawRedDot(cg, at: projection.pixel(me), showsHeading: false)
        }.jpegData(compressionQuality: jpegQuality)
    }

    private static func draw(_ size: CGSize, _ body: (CGContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            land.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            body(context.cgContext)
        }
    }

    private static func path(_ line: MKPolyline, _ projection: Projection) -> UIBezierPath {
        let path = UIBezierPath()
        let points = line.points()
        for i in 0..<line.pointCount {
            let p = projection.pixel(points[i])
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        return path
    }

    private static func drawRoads(_ roads: [MapRoad], _ projection: Projection, _ size: CGSize, in cg: CGContext, scale: CGFloat) {
        // Everything on screen lies within this square, whichever way is up.
        let reach = hypot(size.width, size.height) / projection.pixelsPerPoint
        let visible = MKMapRect(x: projection.center.x - reach, y: projection.center.y - reach, width: reach * 2, height: reach * 2)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        cg.setStrokeColor(road.cgColor)
        for item in roads where item.bounds.intersects(visible) {
            cg.setLineWidth(max(1.5, item.width * scale))
            cg.addLines(between: item.points.map(projection.pixel))
            cg.strokePath()
        }
    }

    private static func stroke(_ path: UIBezierPath, in cg: CGContext, width: CGFloat) {
        cg.setLineJoin(.round)
        cg.setLineCap(.round)
        for (color, width) in [(UIColor.black, width + 6), (accent, width)] {
            cg.setStrokeColor(color.cgColor)
            cg.setLineWidth(width)
            cg.addPath(path.cgPath)
            cg.strokePath()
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
