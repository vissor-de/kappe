// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Testing
@testable import KappeCapture

@Suite struct CropMathTests {
    let display = CGSize(width: 1440, height: 900)

    @Test func onePointIsOnePixelAt1x() {
        let r = SelectionGeometry.pixelRect(for: CGRect(x: 100, y: 50, width: 560, height: 340),
                                            displaySize: display, imageSize: display)
        #expect(r == CGRect(x: 100, y: 50, width: 560, height: 340))
        #expect(SelectionGeometry.scale(displaySize: display, imageSize: display) == 1)
    }

    @Test func onePointIsTwoPixelsAt2x() {
        let image = CGSize(width: 2880, height: 1800)
        let r = SelectionGeometry.pixelRect(for: CGRect(x: 100, y: 50, width: 560, height: 340),
                                            displaySize: display, imageSize: image)
        #expect(r == CGRect(x: 200, y: 100, width: 1120, height: 680))
        #expect(SelectionGeometry.scale(displaySize: display, imageSize: image) == 2)
    }

    @Test func halfPointsRoundToWholePixelsAt1x() {
        let r = SelectionGeometry.pixelRect(for: CGRect(x: 10.4, y: 10.6, width: 20.2, height: 20),
                                            displaySize: display, imageSize: display)
        #expect(r == CGRect(x: 10, y: 11, width: 21, height: 20))
    }

    @Test func halfPointsStayExactAt2x() {
        let r = SelectionGeometry.pixelRect(for: CGRect(x: 10.5, y: 0.5, width: 1.5, height: 2),
                                            displaySize: display, imageSize: CGSize(width: 2880, height: 1800))
        #expect(r == CGRect(x: 21, y: 1, width: 3, height: 4))
    }

    @Test func selectionIsClampedToItsDisplay() {
        let r = SelectionGeometry.pixelRect(for: CGRect(x: 1400, y: 880, width: 300, height: 300),
                                            displaySize: display, imageSize: CGSize(width: 2880, height: 1800))
        #expect(r == CGRect(x: 2800, y: 1760, width: 80, height: 40))
        let negative = SelectionGeometry.pixelRect(for: CGRect(x: -50, y: -20, width: 100, height: 60),
                                                   displaySize: display, imageSize: display)
        #expect(negative == CGRect(x: 0, y: 0, width: 50, height: 40))
    }

    @Test func emptyOrOutsideSelectionGivesNothing() {
        #expect(SelectionGeometry.pixelRect(for: .zero, displaySize: display, imageSize: display) == nil)
        #expect(SelectionGeometry.pixelRect(for: CGRect(x: 2000, y: 0, width: 10, height: 10),
                                            displaySize: display, imageSize: display) == nil)
    }
}

@Suite struct SelectionTests {
    let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)

    @Test func dragInAnyDirection() {
        let r = SelectionGeometry.rect(anchor: CGPoint(x: 300, y: 300), to: CGPoint(x: 100, y: 200),
                                       square: false, fromCenter: false, in: bounds)
        #expect(r == CGRect(x: 100, y: 200, width: 200, height: 100))
    }

    @Test func dragStopsAtDisplayEdge() {
        let r = SelectionGeometry.rect(anchor: CGPoint(x: 1400, y: 800), to: CGPoint(x: 2000, y: 1200),
                                       square: false, fromCenter: false, in: bounds)
        #expect(r == CGRect(x: 1400, y: 800, width: 40, height: 100))
    }

    @Test func shiftMakesASquare() {
        let r = SelectionGeometry.rect(anchor: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 150),
                                       square: true, fromCenter: false, in: bounds)
        #expect(r == CGRect(x: 100, y: 100, width: 200, height: 200))
        let clipped = SelectionGeometry.rect(anchor: CGPoint(x: 100, y: 850), to: CGPoint(x: 300, y: 890),
                                             square: true, fromCenter: false, in: bounds)
        #expect(clipped == CGRect(x: 100, y: 850, width: 50, height: 50))
    }

    @Test func optionGrowsFromCentre() {
        let r = SelectionGeometry.rect(anchor: CGPoint(x: 500, y: 400), to: CGPoint(x: 600, y: 450),
                                       square: false, fromCenter: true, in: bounds)
        #expect(r == CGRect(x: 400, y: 350, width: 200, height: 100))
        let edge = SelectionGeometry.rect(anchor: CGPoint(x: 50, y: 400), to: CGPoint(x: 200, y: 450),
                                          square: false, fromCenter: true, in: bounds)
        #expect(edge == CGRect(x: 0, y: 350, width: 100, height: 100))
    }

    @Test func edgeHandleChangesOneSide() {
        let o = CGRect(x: 100, y: 100, width: 200, height: 100)
        let r = SelectionGeometry.resize(o, handle: .right, to: CGPoint(x: 450, y: 0),
                                         square: false, fromCenter: false, in: bounds)
        #expect(r == CGRect(x: 100, y: 100, width: 350, height: 100))
        let flipped = SelectionGeometry.resize(o, handle: .top, to: CGPoint(x: 0, y: 250),
                                               square: false, fromCenter: false, in: bounds)
        #expect(flipped == CGRect(x: 100, y: 200, width: 200, height: 50))
    }

    @Test func cornerHandleKeepsOppositeCorner() {
        let o = CGRect(x: 100, y: 100, width: 200, height: 100)
        let r = SelectionGeometry.resize(o, handle: .topLeft, to: CGPoint(x: 50, y: 20),
                                         square: false, fromCenter: false, in: bounds)
        #expect(r == CGRect(x: 50, y: 20, width: 250, height: 180))
    }

    @Test func moveKeepsSizeAndStaysOnDisplay() {
        let o = CGRect(x: 100, y: 100, width: 200, height: 100)
        #expect(SelectionGeometry.move(o, by: CGVector(dx: 10, dy: -1), in: bounds)
                == CGRect(x: 110, y: 99, width: 200, height: 100))
        #expect(SelectionGeometry.move(o, by: CGVector(dx: 5000, dy: -5000), in: bounds)
                == CGRect(x: 1240, y: 0, width: 200, height: 100))
    }

    @Test func sizeLabel() {
        #expect(SelectionGeometry.sizeLabel(for: CGRect(x: 0, y: 0, width: 560, height: 340)) == "560 × 340")
    }
}
