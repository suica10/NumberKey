import XCTest
import CoreGraphics
@testable import PhraseStore

/// 文字キー領域の静的ヒット分割 (KeyHitTiling)。寸法は 402pt 幅の自動
/// レイアウト (KeyboardCanvas.layoutSubviews) と同じ式で組む。
final class KeyHitTilingTests: XCTestCase {
    private let width: CGFloat = 402
    private var edge: CGFloat { width * 9 / 1206 }
    private var gap: CGFloat { width * 20 / 1206 }
    private var keyWidth: CGFloat { (width - 2 * edge - 9 * gap) / 10 }
    private let heights: [CGFloat] = [38, 43, 43, 43]
    private let ys: [CGFloat] = [3, 52, 106, 160]

    /// [数字行10, 上段10, 中段9, (シフト + 下段7 + 削除)]
    private var faces: [[CGRect]] {
        func row(_ index: Int, count: Int, centered: Bool) -> [CGRect] {
            let span = CGFloat(count) * keyWidth + CGFloat(count - 1) * gap
            let start = centered ? (width - span) / 2 : edge
            return (0..<count).map { CGRect(x: start + CGFloat($0) * (keyWidth + gap), y: ys[index], width: keyWidth, height: heights[index]) }
        }
        let side = keyWidth * 1.34
        let shift = CGRect(x: edge, y: ys[3], width: side, height: heights[3])
        let delete = CGRect(x: width - edge - side, y: ys[3], width: side, height: heights[3])
        return [row(0, count: 10, centered: false), row(1, count: 10, centered: false),
                row(2, count: 9, centered: true), [shift] + row(3, count: 7, centered: true) + [delete]]
    }
    private var area: CGRect { CGRect(x: 0, y: ys[0], width: width, height: ys[3] + heights[3] - ys[0]) }
    private var tiles: [[CGRect]] { KeyHitTiling.territories(rows: faces, area: area) }

    private func assertResolves(_ point: CGPoint, _ row: Int, _ column: Int, file: StaticString = #filePath, line: UInt = #line) {
        let hit = KeyHitTiling.resolve(point, in: tiles)
        XCTAssertEqual(hit?.row, row, "row for \(point)", file: file, line: line)
        XCTAssertEqual(hit?.column, column, "column for \(point)", file: file, line: line)
    }

    func testPointOnFaceResolvesToThatKey() {
        for (r, row) in faces.enumerated() {
            for (c, face) in row.enumerated() {
                assertResolves(CGPoint(x: face.midX, y: face.midY), r, c)
                assertResolves(CGPoint(x: face.minX + 0.1, y: face.minY + 0.1), r, c)
                assertResolves(CGPoint(x: face.maxX - 0.1, y: face.maxY - 0.1), r, c)
            }
        }
    }

    func testHorizontalGapSplitsAtMidpoint() {
        let q = faces[1][0], w = faces[1][1]
        let mid = (q.maxX + w.minX) / 2
        assertResolves(CGPoint(x: q.maxX + 0.5, y: q.midY), 1, 0)
        assertResolves(CGPoint(x: mid - 0.01, y: q.midY), 1, 0)
        assertResolves(CGPoint(x: mid + 0.01, y: q.midY), 1, 1)
        assertResolves(CGPoint(x: w.minX - 0.5, y: q.midY), 1, 1)
    }

    func testVerticalGapSplitsAtMidpoint() {
        // 上段 (q 行) と中段 (a 行) の間。中段は半キーずれているので x は両方の面に掛かる位置。
        let upper = faces[1][1], lower = faces[2][0]
        let x = (upper.minX + lower.maxX) / 2
        let mid = (upper.maxY + lower.minY) / 2
        assertResolves(CGPoint(x: x, y: upper.maxY + 0.5), 1, 1)
        assertResolves(CGPoint(x: x, y: mid - 0.01), 1, 1)
        assertResolves(CGPoint(x: x, y: mid + 0.01), 2, 0)
        assertResolves(CGPoint(x: x, y: lower.minY - 0.5), 2, 0)
    }

    func testMarginsExtendToAreaEdges() {
        let a = faces[2][0], l = faces[2][8]
        assertResolves(CGPoint(x: 0.5, y: a.midY), 2, 0)
        assertResolves(CGPoint(x: a.minX - 0.5, y: a.midY), 2, 0)
        assertResolves(CGPoint(x: width - 0.5, y: l.midY), 2, 8)
        assertResolves(CGPoint(x: 0, y: faces[1][0].midY), 1, 0)
    }

    func testCornersResolveToCornerKeys() {
        assertResolves(CGPoint(x: 0, y: area.minY), 0, 0)
        assertResolves(CGPoint(x: width - 0.01, y: area.minY), 0, 9)
        assertResolves(CGPoint(x: 0, y: area.maxY - 0.01), 3, 0)            // シフト
        assertResolves(CGPoint(x: width - 0.01, y: area.maxY - 0.01), 3, 8) // 削除
    }

    func testShiftAndDeleteSplitWideSideGapsAtMidpoint() {
        let shift = faces[3][0], z = faces[3][1], m = faces[3][7], delete = faces[3][8]
        let left = (shift.maxX + z.minX) / 2, right = (m.maxX + delete.minX) / 2
        assertResolves(CGPoint(x: left - 0.01, y: z.midY), 3, 0)
        assertResolves(CGPoint(x: left + 0.01, y: z.midY), 3, 1)
        assertResolves(CGPoint(x: right - 0.01, y: z.midY), 3, 7)
        assertResolves(CGPoint(x: right + 0.01, y: z.midY), 3, 8)
    }

    func testOutsideAreaResolvesToNothing() {
        XCTAssertNil(KeyHitTiling.resolve(CGPoint(x: 100, y: area.minY - 0.5), in: tiles))
        XCTAssertNil(KeyHitTiling.resolve(CGPoint(x: 100, y: area.maxY + 0.5), in: tiles))
    }

    func testEveryPointInAreaHasExactlyOneKey() {
        let all = tiles.flatMap { $0 }
        var y = area.minY
        while y < area.maxY {
            var x = area.minX
            while x < area.maxX {
                let point = CGPoint(x: x, y: y)
                XCTAssertEqual(all.filter { $0.contains(point) }.count, 1, "\(point)")
                x += 0.5
            }
            y += 0.5
        }
    }

    func testTerritoriesContainTheirFaces() {
        for (faceRow, tileRow) in zip(faces, tiles) {
            for (face, tile) in zip(faceRow, tileRow) { XCTAssertTrue(tile.contains(face), "\(tile) ⊉ \(face)") }
        }
    }
}
