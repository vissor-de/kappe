// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Testing
@testable import KappeCore

@Suite struct WindowPresentationTests {
    typealias State = WindowPresentation.State

    // MARK: Policy

    @Test func libraryFromTheMenuBarTurnsRegularFirst() {
        let plan = WindowPresentation.plan(for: State(needsRegularPolicy: true, policy: .accessory))
        #expect(plan.setRegularPolicy)
    }

    @Test func alreadyRegularOrNotNeededLeavesThePolicy() {
        #expect(!WindowPresentation.plan(for: State(needsRegularPolicy: true, policy: .regular)).setRegularPolicy)
        #expect(!WindowPresentation.plan(for: State(needsRegularPolicy: false, policy: .accessory)).setRegularPolicy)
        // Settings over an open Library: Kappe stays regular (only the Library's closing turns it back).
        #expect(!WindowPresentation.plan(for: State(needsRegularPolicy: false, policy: .regular)).setRegularPolicy)
    }

    // MARK: Menu panel

    @Test func openMenuPanelCloses() {
        #expect(WindowPresentation.plan(for: State(menuPanelOpen: true)).closeMenuPanel)
        #expect(!WindowPresentation.plan(for: State(menuPanelOpen: false)).closeMenuPanel)
    }

    // MARK: Activation

    @Test func inactiveKappeActivatesCooperativelyAndWaits() {
        // The usual case: a click in the non-activating menu panel or Shelf, while another app is active.
        let plan = WindowPresentation.plan(for: State(menuPanelOpen: true, appActive: false))
        #expect(plan.activation == .cooperative)
        #expect(plan.awaitActivation)
    }

    @Test func activeKappeNeitherActivatesNorWaits() {
        let plan = WindowPresentation.plan(for: State(appActive: true))
        #expect(plan.activation == .none)
        #expect(!plan.awaitActivation)
    }

    @Test func benchmarkRunStaysConcealed() {
        let plan = WindowPresentation.plan(for: State(concealed: true, needsRegularPolicy: true, menuPanelOpen: true,
                                                      appActive: false, center: true))
        #expect(plan.concealOnly)
        #expect(plan.activation == .none)
        #expect(!plan.setRegularPolicy)
        #expect(!plan.closeMenuPanel)
        #expect(!plan.awaitActivation)
        #expect(plan.placement == .centerOnPointerScreen)
    }

    // MARK: Display and Space

    @Test func newWindowCentresOnThePointerScreen() {
        #expect(WindowPresentation.plan(for: State(windowVisible: false, center: true)).placement == .centerOnPointerScreen)
    }

    @Test func reopenedWindowFollowsTheUserToAnotherDisplay() {
        let elsewhere = State(windowVisible: false, windowOnPointerScreen: false, center: false)
        #expect(WindowPresentation.plan(for: elsewhere).placement == .centerOnPointerScreen)
        let here = State(windowVisible: false, windowOnPointerScreen: true, center: false)
        #expect(WindowPresentation.plan(for: here).placement == .keep)
    }

    @Test func openWindowOnAnotherSpaceMovesToTheActiveSpace() {
        let plan = WindowPresentation.plan(for: State(windowVisible: true, windowOnActiveSpace: false, windowOnPointerScreen: false))
        #expect(plan.placement == .moveToActiveSpace)
    }

    @Test func openWindowHereStaysWhereItIs() {
        // Even a caller asking to centre does not move a window the user already has open.
        let plan = WindowPresentation.plan(for: State(windowVisible: true, windowOnActiveSpace: true,
                                                      windowOnPointerScreen: false, center: true))
        #expect(plan.placement == .keep)
    }

    @Test func minimisedWindowComesBack() {
        let plan = WindowPresentation.plan(for: State(windowVisible: false, windowMinimized: true, windowOnPointerScreen: false))
        #expect(plan.deminiaturize)
        #expect(plan.placement == .keep)
    }

    // MARK: Geometry

    @Test func centredSitsAboveTheMiddle() {
        let visible = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let frame = WindowPresentation.centered(CGRect(x: 3000, y: 50, width: 400, height: 200), in: visible)
        #expect(frame == CGRect(x: 300, y: 400, width: 400, height: 200))
        #expect(visible.maxY - frame.maxY < frame.minY - visible.minY)
    }

    @Test func centredOnASecondDisplayAndClamped() {
        let visible = CGRect(x: -1440, y: 100, width: 1440, height: 875)
        let frame = WindowPresentation.centered(CGRect(x: 0, y: 0, width: 1600, height: 900), in: visible)
        #expect(frame == visible)
    }
}
