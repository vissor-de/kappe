// SPDX-License-Identifier: GPL-3.0-or-later

@testable import KappeShelf
import Testing

@Suite struct ShelfAutoHideTests {
    @Test func aCaptureStartsTheSixSecondTimer() {
        var t = ShelfAutoHide(enabled: true)
        #expect(t.deadline == nil)
        t.opened(.capture, at: 100)
        #expect(t.deadline == 106)
        #expect(!t.shouldHide(at: 105.9))
        #expect(t.shouldHide(at: 106))
        #expect(ShelfAutoHide.fadeDuration == 0.2)
    }

    @Test func aNewCaptureResetsTheTimer() {
        var t = ShelfAutoHide(enabled: true)
        t.opened(.capture, at: 100)
        t.opened(.capture, at: 104)
        #expect(t.deadline == 110)
        #expect(!t.shouldHide(at: 106))
    }

    @Test func hoverPausesAndLeavingRestartsFromSix() {
        var t = ShelfAutoHide(enabled: true)
        t.opened(.capture, at: 100)
        t.began(.pointer, at: 103)
        #expect(t.deadline == nil)
        #expect(!t.shouldHide(at: 200))
        t.ended(.pointer, at: 200)
        #expect(t.deadline == 206)
    }

    @Test func dragAndMenuPauseUntilEveryHoldEnds() {
        var t = ShelfAutoHide(enabled: true)
        t.opened(.capture, at: 0)
        t.began(.pointer, at: 1)
        t.began(.drag, at: 2)
        t.ended(.pointer, at: 3)        // the drag leaves the Shelf
        #expect(t.deadline == nil)
        t.ended(.drag, at: 10)
        #expect(t.deadline == 16)

        t.began(.pointer, at: 11)
        t.began(.menu, at: 12)
        t.ended(.pointer, at: 13)       // the menu covers the Shelf
        #expect(t.deadline == nil)
        t.ended(.menu, at: 20)
        #expect(t.deadline == 26)
    }

    @Test func aCaptureWhileHoveredStaysPaused() {
        var t = ShelfAutoHide(enabled: true)
        t.opened(.capture, at: 0)
        t.began(.pointer, at: 1)
        t.opened(.capture, at: 2)
        #expect(t.deadline == nil)
        t.ended(.pointer, at: 5)
        #expect(t.deadline == 11)
    }

    @Test func switchedOffThereIsNoTimer() {
        var t = ShelfAutoHide(enabled: false)
        t.opened(.capture, at: 0)
        t.began(.pointer, at: 1)
        t.ended(.pointer, at: 2)
        #expect(t.deadline == nil)
        #expect(!t.shouldHide(at: 1000))
        // Switched on while the Shelf shows: the timer starts then; off again: it stops.
        t.setEnabled(true, at: 50)
        #expect(t.deadline == 56)
        t.setEnabled(false, at: 51)
        #expect(t.deadline == nil)
    }

    @Test func openedFromTheMenuWaitsForThePointerToLeave() {
        var t = ShelfAutoHide(enabled: true)
        t.opened(.menu, at: 0)
        #expect(t.deadline == nil)
        #expect(!t.shouldHide(at: 600))
        t.began(.menu, at: 1)           // a menu alone does not start it either
        t.ended(.menu, at: 2)
        #expect(t.deadline == nil)
        t.began(.pointer, at: 10)
        #expect(t.deadline == nil)
        t.ended(.pointer, at: 20)
        #expect(t.deadline == 26)
        // A capture after that behaves as usual.
        t.opened(.capture, at: 30)
        #expect(t.deadline == 36)
    }

    @Test func aCaptureAfterTheMenuStartsTheTimer() {
        var t = ShelfAutoHide(enabled: true)
        t.opened(.menu, at: 0)
        t.opened(.capture, at: 5)
        #expect(t.deadline == 11)
    }

    @Test func hiddenForgetsEverythingAndIgnoresStrayEvents() {
        var t = ShelfAutoHide(enabled: true)
        t.opened(.capture, at: 0)
        t.began(.drag, at: 1)
        t.hidden()
        #expect(t.deadline == nil && t.holds.isEmpty)
        // A late drag end or hover after hiding does nothing.
        t.ended(.drag, at: 2)
        t.began(.pointer, at: 3)
        #expect(t.deadline == nil && t.holds.isEmpty)
        t.opened(.capture, at: 10)
        #expect(t.deadline == 16)
    }

    @Test func anEndWithoutABeginChangesNothing() {
        var t = ShelfAutoHide(enabled: true)
        t.opened(.menu, at: 0)
        t.ended(.pointer, at: 1)        // no enter was seen: still waiting for the pointer
        #expect(t.deadline == nil)
    }
}
