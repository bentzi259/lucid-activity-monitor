import AppKit

/// Scene labels are placed from layout() and updated every sample. Setting the same text or colour again still invalidates the field
/// (it redraws and, in a layer-backed tree, rebuilds its drawing layer), so these only write what changed. Return true when it did.
extension NSTextField {
    @discardableResult func setText(_ s: String) -> Bool {
        guard stringValue != s else { return false }
        stringValue = s; return true
    }
    @discardableResult func setColor(_ c: NSColor) -> Bool {
        guard textColor != c else { return false }
        textColor = c; return true
    }
    @discardableResult func setAttributed(_ a: NSAttributedString) -> Bool {
        guard !attributedStringValue.isEqual(to: a) else { return false }
        attributedStringValue = a; return true
    }
    /// sizeToFit only when the text or font changed since the last fit (a label that did not change keeps its size).
    func fit(changed: Bool) { if changed || frame.size == .zero { sizeToFit() } }
}
