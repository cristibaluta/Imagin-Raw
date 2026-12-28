//
//  PhotoState.swift
//  Imagin Raw
//
//  Created by Cristian Baluta on 01.08.2026.
//

import Foundation

enum PhotoState: String {
    case none
    case rejected = "Rejected"
    case copy = "To Copy"
}

/// Keeps the rejected / to copy marks while the app is running, so they survive album changes.
/// Keys are `PhotoItem.stateKey`.
final class PhotoStateStore: @unchecked Sendable {

    static let shared = PhotoStateStore()

    private let lock = NSLock()
    private var states: [String: PhotoState] = [:]

    func state(for key: String) -> PhotoState {
        lock.withLock { states[key] ?? PhotoState.none }
    }

    func set(_ state: PhotoState, for key: String) {
        lock.withLock { states[key] = state == PhotoState.none ? nil : state }
    }

    /// Call when a file is renamed, so its mark follows it.
    func move(from oldKey: String, to newKey: String) {
        lock.withLock { states[newKey] = states.removeValue(forKey: oldKey) }
    }
}
