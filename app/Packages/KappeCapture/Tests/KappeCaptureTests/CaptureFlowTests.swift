// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import KappeCore
import Testing
@testable import KappeCapture

@Suite struct RepeatRegionTests {
    let displays: [CGDirectDisplayID: CGSize] = [1: CGSize(width: 1440, height: 900), 2: CGSize(width: 1920, height: 1080)]

    @Test func capturesStoredRectOnItsDisplay() {
        let last = LastRegion(displayID: 2, x: 100, y: 50, width: 560, height: 340)
        #expect(RepeatRegion.plan(for: last, displays: displays)
                == .capture(displayID: 2, rect: CGRect(x: 100, y: 50, width: 560, height: 340)))
    }

    @Test func noStoredRegionStartsRegionCapture() {
        #expect(RepeatRegion.plan(for: nil, displays: displays) == .selectRegion)
    }

    @Test func goneDisplayStartsRegionCapture() {
        let last = LastRegion(displayID: 7, x: 0, y: 0, width: 100, height: 100)
        #expect(RepeatRegion.plan(for: last, displays: displays) == .selectRegion)
    }

    @Test func smallerDisplayClampsTheRect() {
        let last = LastRegion(displayID: 1, x: 1300, y: 800, width: 400, height: 300)
        #expect(RepeatRegion.plan(for: last, displays: displays)
                == .capture(displayID: 1, rect: CGRect(x: 1300, y: 800, width: 140, height: 100)))
    }

    @Test func rectNowOffTheDisplayStartsRegionCapture() {
        let last = LastRegion(displayID: 1, x: 1500, y: 100, width: 200, height: 200)
        #expect(RepeatRegion.plan(for: last, displays: displays) == .selectRegion)
    }

    @Test func roundTripsThroughLastRegion() {
        let rect = CGRect(x: 10.5, y: 20, width: 30, height: 40)
        let last = RepeatRegion.lastRegion(displayID: 1, rect: rect)
        #expect(RepeatRegion.plan(for: last, displays: displays) == .capture(displayID: 1, rect: rect))
    }
}

@Suite struct TimerTests {
    @Test func timerCyclesOffThreeFiveTen() {
        #expect(CaptureTimer.off.next == .three)
        #expect(CaptureTimer.three.next == .five)
        #expect(CaptureTimer.five.next == .ten)
        #expect(CaptureTimer.ten.next == .off)
    }

    @Test func countsDownAndFires() {
        var c = Countdown(seconds: 3)
        #expect(c.state == .counting(remaining: 3))
        #expect(c.tick() == .counting(remaining: 2))
        #expect(c.tick() == .counting(remaining: 1))
        #expect(c.tick() == .fire)
        #expect(c.tick() == .fire)   // stays fired
    }

    @Test func zeroSecondsFiresAtOnce() {
        #expect(Countdown(seconds: 0).state == .fire)
    }

    @Test func escapeCancelsWhileCounting() {
        var c = Countdown(seconds: 5)
        c.tick()
        #expect(c.cancel() == .cancelled)
        #expect(c.tick() == .cancelled)   // no fire after cancel
    }

    @Test func cancelAfterFireChangesNothing() {
        var c = Countdown(seconds: 1)
        c.tick()
        #expect(c.cancel() == .fire)
    }

    @Test func spaceCyclesWindowBackground() {
        #expect(WindowBackground.none.next == .light)
        #expect(WindowBackground.wallpaper.next == .none)
    }
}

@Suite struct WindowComposerTests {
    @Test func paddingAddsPointsTimesScaleOnEachSide() {
        let l = WindowComposer.layout(windowPixels: CGSize(width: 2160, height: 1400), scale: 2, padding: 32)
        #expect(l.canvas == CGSize(width: 2288, height: 1528))
        #expect(l.window == CGRect(x: 64, y: 64, width: 2160, height: 1400))
    }

    @Test func paddingAt1x() {
        let l = WindowComposer.layout(windowPixels: CGSize(width: 1080, height: 700), scale: 1, padding: 64)
        #expect(l.canvas == CGSize(width: 1208, height: 828))
        #expect(l.window.origin == CGPoint(x: 64, y: 64))
    }

    @Test func noPaddingIsTheWindowSize() {
        let l = WindowComposer.layout(windowPixels: CGSize(width: 800, height: 600), scale: 2, padding: 0)
        #expect(l.canvas == CGSize(width: 800, height: 600))
        #expect(l.window == CGRect(x: 0, y: 0, width: 800, height: 600))
    }

    @Test func wallpaperFillsAndCentres() {
        // Wider wallpaper on a squarer canvas: height fits, width overflows equally on both sides.
        let r = WindowComposer.aspectFill(CGSize(width: 3000, height: 1000), in: CGSize(width: 1000, height: 1000))
        #expect(r == CGRect(x: -1000, y: 0, width: 3000, height: 1000))
        let tall = WindowComposer.aspectFill(CGSize(width: 500, height: 1000), in: CGSize(width: 1000, height: 500))
        #expect(tall == CGRect(x: 0, y: -750, width: 1000, height: 2000))
    }

    @Test func composedImageHasCanvasSize() throws {
        let ctx = try #require(CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let window = try #require(ctx.makeImage())
        let out = try #require(WindowComposer.compose(window: window, scale: 2, background: .light, padding: 32, wallpaper: nil))
        #expect(out.width == 40 + 128)
        #expect(out.height == 30 + 128)
        let same = try #require(WindowComposer.compose(window: window, scale: 2, background: .none, padding: 0, wallpaper: nil))
        #expect(same === window)
    }
}
