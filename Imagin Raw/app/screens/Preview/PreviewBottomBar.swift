//
//  PreviewBottomBar.swift
//  Imagin Raw
//

import SwiftUI

struct PreviewBottomBar: View {

    @ObservedObject var viewModel: PreviewViewModel
    @Binding var showExportPanel: Bool
    @Binding var gridType: GridType

    var body: some View {
        HStack(spacing: 0) {
            if let photo = viewModel.photos?.first, let exifData = photo.exif {
                if viewModel.exifIsExpanded || gridType == .large {
                    ExifExtendedView(exifData: exifData,
                                     fileSize: photo.fileSizeBytes,
                                     dateCreated: photo.dateCreated,
                                     gridType: $gridType)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if gridType != .large {
                            viewModel.toggleExifExpanded()
                        }
                    }
                } else {
                    ExifCompactView(exifData: exifData,
                                    fileSize: photo.fileSizeBytes,
                                    dateCreated: photo.exif?.dateCaptured)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        viewModel.toggleExifExpanded()
                    }
                }

                Spacer()
            }

            VStack(spacing: 0) {
                if viewModel.exifIsExpanded || gridType == .large {
                    Spacer()
                }

                HStack(spacing: 0) {
                    if viewModel.photos?.count == 1 {
                        if hasHDRPhotos {
                            separator
                            hdrButton
                        }
                        separator
                        zoomButton
                        separator
                        exportButton
                    } else if (viewModel.photos?.count ?? 0) > 1 {
                        if hasHDRPhotos {
                            separator
                            hdrButton
                        }
                        separator
                        zoomButton
                    }
                }
                .frame(height: 40)
            }
        }
        .frame(height: gridType == .large ? 142 : (viewModel.exifIsExpanded ? 88 : 40))
    }

    @ViewBuilder
    private var separator: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.25))
            .frame(width: 1, height: 14)
    }

    /// The HDR switch is only relevant when at least one displayed photo has HDR data.
    private var hasHDRPhotos: Bool {
        viewModel.photos?.contains(where: { $0.hasGainMap }) ?? false
    }

    @ViewBuilder
    private var hdrButton: some View {
        Button(action: {
            viewModel.toggleHDR()
        }) {
            Text(viewModel.hdrEnabled ? "HDR: ON" : "HDR: OFF")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(viewModel.hdrEnabled ? .accentColor : .secondary)
                .padding(.horizontal, 10)
        }
        .buttonStyle(PlainButtonStyle())
        .help("Show HDR photos in HDR or SDR (applies to all photos until the app quits)")
    }

    @ViewBuilder
    private var zoomButton: some View {
        let isMulti = (viewModel.photos?.count ?? 0) > 1
        let isActive = isMulti ? viewModel.isMultiZoomed : viewModel.fullResImage != nil
        let isLoading = isMulti ? viewModel.isLoadingMultiFullRes : viewModel.isLoadingFullRes

        Button(action: {
            if isMulti {
                viewModel.toggleMultiZoom()
            } else if viewModel.fullResImage != nil {
                viewModel.exitZoom()
            } else {
                viewModel.loadFullResolution()
            }
        }) {
            ZStack {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 14, height: 14)
                } else {
                    Image(systemName: isActive ? "minus.magnifyingglass" : "plus.magnifyingglass")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(isActive ? .accentColor : .secondary)
                }
            }
            .frame(width: 20, height: 20)
            .padding(.horizontal, 10)
        }
        .buttonStyle(PlainButtonStyle())
        .disabled(!isMulti && isLoading)
        .help(isActive ? "Exit zoom (Z)" : "Zoom to 100% (Z)")
    }

    @ViewBuilder
    private var exportButton: some View {
        Button(action: {
            showExportPanel.toggle()
        }) {
            Image(systemName: "rectangle.center.inset.filled")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(showExportPanel ? .accentColor : .secondary)
                .padding(.trailing, 12)
                .padding(.leading, 10)
        }
        .buttonStyle(PlainButtonStyle())
        .help("Export: add borders / change canvas")
    }

    @ViewBuilder
    private var pdfButton: some View {
        Button(action: {
            viewModel.showPDFEditor = true
        }) {
            Image(systemName: "text.rectangle.page")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(showExportPanel ? .accentColor : .secondary)
                .padding(.trailing, 12)
                .padding(.leading, 10)
        }
        .buttonStyle(PlainButtonStyle())
        .help("Create PDF from selected photos")
    }

    @ViewBuilder
    private var exportJPEGButton: some View {
        Button(action: {
            viewModel.exportEmbeddedJPEGs()
        }) {
            Image(systemName: "photo.badge.arrow.down")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.secondary)
                .padding(.trailing, 12)
                .padding(.leading, 10)
        }
        .buttonStyle(PlainButtonStyle())
        .help("Export embedded JPEGs from the selected raw photos")
    }

    @ViewBuilder
    private var videoButton: some View {
        Button(action: {
            viewModel.showVideoEditor = true
        }) {
            Image(systemName: "movieclapper")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(showExportPanel ? .accentColor : .secondary)
                .padding(.trailing, 12)
                .padding(.leading, 10)
        }
        .buttonStyle(PlainButtonStyle())
        .help("Create movie clip from selected photos")
    }
}
