//
//  DockClickTests.swift
//  DisplayTunerTests
//
//  Kapsam: Dock simgesinde tıklama / uzun basma / sürükleme / değiştirici tuş ayrımı (D-174).
//

import CoreGraphics
import Testing
@testable import DisplayTuner

struct DockClickTests {
    private func click(_ x: CGFloat, _ time: Double, _ flags: CGEventFlags = []) -> DockClick {
        DockClick(point: CGPoint(x: x, y: 0), time: time, flags: flags)
    }

    @Test func shortPressIsClick() { #expect(click(0, 0).isClick(endingAt: click(2, 0.1))) }
    @Test func longPressIsNotClick() { #expect(!click(0, 0).isClick(endingAt: click(0, 0.8))) }
    @Test func dragIsNotClick() { #expect(!click(0, 0).isClick(endingAt: click(40, 0.1))) }

    @Test func modifiersAreLeftToDock() {
        #expect(click(0, 0).isPlain)
        #expect(!click(0, 0, .maskCommand).isPlain)
        #expect(!click(0, 0, .maskControl).isPlain)
        #expect(click(0, 0, .maskAlphaShift).isPlain)   // caps lock engel değil
    }
}
