//
//  AboutPanel.swift
//  Imagin Raw
//
//  The standard macOS About panel with credits: open source notice and the libraries in use.
//

#if os(macOS)
import AppKit

enum AboutPanel {

    static let repositoryURL = "https://github.com/cristibaluta/Imagin-Raw"

    private struct Library {
        let name: String
        let url: String
        let purpose: String
    }

    private static let libraries: [Library] = [
        Library(name: "LibRaw",
                url: "https://www.libraw.org",
                purpose: "RAW decoding, used together with Apple's native ImageIO framework"),
        Library(name: "ImageIO",
                url: "https://developer.apple.com/documentation/imageio",
                purpose: "Apple's native framework for reading images, previews and metadata")
    ]

    @MainActor
    static func show() {
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits()])
        NSApp.activate(ignoringOtherApps: true)
    }

    private static func credits() -> NSAttributedString {
        let center = NSMutableParagraphStyle()
        center.alignment = .center
        center.paragraphSpacing = 6

        let body: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: center
        ]
        let heading: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 11),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: center
        ]

        let text = NSMutableAttributedString()
        text.append(NSAttributedString(string: "Imagin Raw is an open source project.\n", attributes: body))
        text.append(link(repositoryURL, url: repositoryURL, base: body))
        text.append(NSAttributedString(string: "\n\n", attributes: body))
        text.append(NSAttributedString(string: "Built with\n", attributes: heading))

        for library in libraries {
            text.append(link(library.name, url: library.url, base: body))
            text.append(NSAttributedString(string: " \u{2014} \(library.purpose)\n", attributes: body))
        }
        return text
    }

    private static func link(_ title: String, url: String, base: [NSAttributedString.Key: Any]) -> NSAttributedString {
        var attributes = base
        attributes[.link] = URL(string: url)
        return NSAttributedString(string: title, attributes: attributes)
    }
}
#endif
