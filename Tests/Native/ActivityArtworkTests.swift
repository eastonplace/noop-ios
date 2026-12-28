#if targetEnvironment(simulator)
import Testing
import UIKit
import SwiftUI
@testable import NOOP
@testable import NOOPLogic

struct ActivityArtworkTests {
    @MainActor @Test func tabDrawingsStayInsideTheRequestedBounds() {
        for tab in SectionTab.allCases {
            for rect in [CGRect(x: 0, y: 0, width: 22, height: 22), CGRect(x: 3, y: 7, width: 25, height: 24)] {
                let active = TabDrawing(tab: tab, selected: true).path(in: rect)
                let idle = TabDrawing(tab: tab, selected: false).path(in: rect)
                #expect(!active.isEmpty && !idle.isEmpty)
                #expect(active != idle)
                #expect(rect.insetBy(dx: -0.01, dy: -0.01).contains(active.boundingRect))
                #expect(rect.insetBy(dx: -0.01, dy: -0.01).contains(idle.boundingRect))
            }
        }
    }

    @MainActor @Test func allSportDrawingsLoadFromTheInstalledSharedBundle() throws {
        for drawing in ActivityArtwork.allCases {
            let image = try #require(UIImage(named: drawing.asset, in: .module, compatibleWith: nil), "\(drawing.asset)")
            #expect(image.size == CGSize(width: 48, height: 48))
            #expect(image.renderingMode != .alwaysTemplate)
        }
    }
}
#endif
