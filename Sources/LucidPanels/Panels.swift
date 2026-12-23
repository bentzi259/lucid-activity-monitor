import AppKit
import LucidCore
import LucidInsight
import LucidDesign

/// Messages from the panels to the window shell.
@MainActor
public protocol PanelsDelegate: AnyObject {
    /// Select and reveal a group or process id in the main table.
    func panels(select id: String)
    /// The user ran an action; the shell may refresh at once.
    func panelsDidRunAction(_ result: ActionResult)
}

// The panels live in InspectorViewController.swift and DiagnosisCardView.swift. Public API:
//   InspectorViewController(facts:series:), .delegate, .update(selectedID:snapshot:), .source / .hooks / .contentHeight
//   DiagnosisCardView, .delegate, .update(findings:), .update(findings:names:), .fittingHeight(forWidth:)
