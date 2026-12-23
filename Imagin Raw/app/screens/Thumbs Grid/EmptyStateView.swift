//
//  EmptyStateView.swift
//  Imagin Raw
//
//  Created by Cristian Baluta on 17.03.2026.
//

import SwiftUI

struct EmptyStateView: View {
    @ObservedObject var viewModel: ThumbGridViewModel
    @ObservedObject var fileSystemModel: FileSystemModel

    @State private var subfolders: [URL] = []

    var body: some View {
        VStack(spacing: 16) {
            Spacer()

            Image(systemName: "photo.on.rectangle")
                .font(.system(size: 48))
                .foregroundColor(.secondary)

            VStack(spacing: 8) {
                Text(viewModel.photos.isEmpty ? "No Supported Photos Found" : "No Photos Match Current Filter")
                    .font(.headline)
                    .foregroundColor(.primary)

                if viewModel.photos.isEmpty {
                    Text("Supported formats: RAW files, JPEG, PNG, TIFF, HEIC, MOV, and more.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                } else {
                    Text("Try adjusting your filter settings to see more photos.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
            }

            if viewModel.photos.isEmpty && !subfolders.isEmpty {
                subfoldersView
                    .padding(.top, 8)
            }

            Spacer()
        }
        .task(id: fileSystemModel.selectedFolder?.url) {
            reloadSubfolders()
        }
        .onReceive(fileSystemModel.folderContentDidChangeSubject) { _ in
            reloadSubfolders()
        }
    }

    // MARK: - Subfolders

    private var subfoldersView: some View {
        VStack(spacing: 6) {
            Text("Subfolders")
                .font(.subheadline)
                .foregroundColor(.secondary)

            Text(subfoldersLinks)
                .font(.body)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
                .frame(maxWidth: 520)
                .padding(.horizontal, 20)
                .tint(.blue)
            .environment(\.openURL, OpenURLAction { url in
                fileSystemModel.openSubfolder(url)
                return .handled
            })
        }
    }

    /// Folder names as blue links separated by commas.
    private var subfoldersLinks: AttributedString {
        var result = AttributedString()
        for (index, url) in subfolders.enumerated() {
            if index > 0 {
                var separator = AttributedString(", ")
                separator.foregroundColor = .secondary
                result += separator
            }
            var link = AttributedString(url.lastPathComponent)
            link.link = url
            link.foregroundColor = .blue
            result += link
        }
        return result
    }

    private func reloadSubfolders() {
        guard let url = fileSystemModel.selectedFolder?.url else {
            subfolders = []
            return
        }
        subfolders = fileSystemModel.subfolderURLs(of: url)
    }
}
