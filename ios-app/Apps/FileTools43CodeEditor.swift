import SwiftUI
import UIKit

struct FileTools43CodeEditor: UIViewRepresentable {
    @Binding var text: String
    let filename: String
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.backgroundColor = .clear
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.keyboardType = .asciiCapable
        view.alwaysBounceVertical = true
        view.delegate = context.coordinator
        view.text = text
        let bar = UIToolbar()
        bar.sizeToFit()
        let c = context.coordinator
        c.view = view
        bar.items = [
            UIBarButtonItem(title: "⇥", style: .plain, target: c, action: #selector(Coordinator.tab)),
            UIBarButtonItem(title: "{ }", style: .plain, target: c, action: #selector(Coordinator.braces)),
            UIBarButtonItem(title: "( )", style: .plain, target: c, action: #selector(Coordinator.parentheses)),
            UIBarButtonItem(title: "[ ]", style: .plain, target: c, action: #selector(Coordinator.brackets)),
            UIBarButtonItem(title: "\"", style: .plain, target: c, action: #selector(Coordinator.quote)),
            UIBarButtonItem(image: UIImage(systemName: "arrow.uturn.backward"), style: .plain, target: c, action: #selector(Coordinator.undo)),
            UIBarButtonItem(image: UIImage(systemName: "arrow.uturn.forward"), style: .plain, target: c, action: #selector(Coordinator.redo)),
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(barButtonSystemItem: .done, target: c, action: #selector(Coordinator.done))
        ]
        view.inputAccessoryView = bar
        c.highlight()
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        if view.text != text, view.markedTextRange == nil {
            let selection = view.selectedRange
            view.text = text
            view.selectedRange = NSRange(location: min(selection.location, (text as NSString).length), length: 0)
            context.coordinator.highlight()
        }
    }
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: FileTools43CodeEditor
        weak var view: UITextView?
        init(_ parent: FileTools43CodeEditor) { self.parent = parent }
        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
            if textView.markedTextRange == nil { highlight() }
        }
        func highlight() {
            guard let view else { return }
            let range = NSRange(location: 0, length: view.textStorage.length)
            view.textStorage.beginEditing()
            view.textStorage.addAttributes([.foregroundColor: UIColor.label, .font: UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)], range: range)
            for span in FileTools43Syntax.spans(view.text, extension: (parent.filename as NSString).pathExtension) {
                let color: UIColor
                switch span.token {
                case .keyword: color = .systemPurple
                case .string: color = .systemGreen
                case .number: color = .systemOrange
                case .comment: color = .secondaryLabel
                }
                view.textStorage.addAttribute(.foregroundColor, value: color, range: span.range)
            }
            view.textStorage.endEditing()
            view.typingAttributes = [.foregroundColor: UIColor.label, .font: UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)]
        }
        private func insert(_ value: String) { view?.insertText(value) }
        @objc func tab() { insert("    ") }
        @objc func braces() { insert("{}") }
        @objc func parentheses() { insert("()") }
        @objc func brackets() { insert("[]") }
        @objc func quote() { insert("\"") }
        @objc func undo() { view?.undoManager?.undo() }
        @objc func redo() { view?.undoManager?.redo() }
        @objc func done() { view?.resignFirstResponder() }
    }
}
