import CoreGraphics
import GridCore

/// Pixel geometry only. Cards, arrow keys, and creation targets retain their original map coordinates.
struct BoardCanvas {
    private let horizontal: Axis
    private let vertical: Axis
    let vacancies: [GridPoint]
    var size: CGSize { CGSize(width: horizontal.length, height: vertical.length) }

    init(spaces: [Space], editable: Bool, reserved: [SpaceRect] = []) {
        let x = Axis(ranges: spaces.map { $0.column..<$0.rect.right }, pitch: MapPresentation.unit.width, editable: editable)
        let y = Axis(ranges: spaces.map { $0.row..<$0.rect.bottom }, pitch: MapPresentation.unit.height, editable: editable)
        horizontal = x
        vertical = y
        // Both sides of a large hole can offer a + at the same pixel. Keep one real,
        // adjacent position per target, including when only the far side has a neighbor.
        var seen = Set<GridPoint>()
        vacancies = editable ? BoardOutline(spaces: spaces, reserved: reserved).vacancies.filter { point in
            seen.insert(GridPoint(row: y.slot(point.row), column: x.slot(point.column))).inserted
        } : []
    }

    func frame(_ rect: SpaceRect) -> CGRect {
        CGRect(x: horizontal.origin(rect.column), y: vertical.origin(rect.row),
               width: CGFloat(rect.width) * horizontal.pitch - MapPresentation.gap,
               height: CGFloat(rect.height) * vertical.pitch - MapPresentation.gap)
    }

    func vacancyFrame(_ point: GridPoint) -> CGRect {
        let x = horizontal.target(point.column), y = vertical.target(point.row)
        return CGRect(x: x.origin, y: y.origin, width: x.size, height: y.size)
    }

    /// Each uninterrupted empty stretch becomes a single creation rail. A multi-cell
    /// card occupies its entire range, even where other rows or columns are blank.
    private struct Axis {
        let pitch: CGFloat
        let rail: CGFloat
        let bands: [Range<Int>]
        var length: CGFloat { origin(bands.last!.upperBound) - MapPresentation.gap + rail }

        init(ranges: [Range<Int>], pitch: CGFloat, editable: Bool) {
            self.pitch = pitch
            rail = editable ? MapPresentation.creationRail : 0
            bands = OccupiedAxis(ranges.isEmpty ? [0..<1] : ranges).bands
        }

        func slot(_ index: Int) -> Int {
            for band in bands {
                if band.contains(index) { return index }
                if index < band.lowerBound { return band.lowerBound - 1 }
            }
            return index
        }

        func origin(_ index: Int) -> CGFloat {
            if index < bands.first!.lowerBound { return rail + CGFloat(index - bands.first!.lowerBound) * pitch }
            var offset = rail
            for (i, band) in bands.enumerated() {
                if index < band.lowerBound { return offset }
                if i > 0 { offset += rail > 0 ? rail + MapPresentation.gap : 0 }
                if index < band.upperBound { return offset + CGFloat(index - band.lowerBound) * pitch }
                offset += CGFloat(band.count) * pitch
            }
            return offset + CGFloat(index - bands.last!.upperBound) * pitch
        }

        func target(_ index: Int) -> (origin: CGFloat, size: CGFloat) {
            if index < bands.first!.lowerBound { return (0, rail - 3) }
            if index >= bands.last!.upperBound { return (length - rail + 3, rail - 3) }
            let occupied = bands.contains { $0.contains(index) }
            return (origin(index), occupied ? pitch - MapPresentation.gap : rail)
        }
    }
}
