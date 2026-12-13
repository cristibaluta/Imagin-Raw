//
//  HDRSettings.swift
//  Imagin Raw
//
//  Created by Cristian Baluta on 13.12.2026.
//


//
//  HDRSettings.swift
//  Imagin Raw
//
//  Session-only HDR switch. Deliberately NOT persisted to UserDefaults: it resets to "on"
//  every time the app launches. Read from decoder threads, hence the lock.
//

import Foundation

final class HDRSettings: @unchecked Sendable {

    static let shared = HDRSettings()

    private let lock = NSLock()
    private var enabled = true

    var isEnabled: Bool {
        get { lock.withLock { enabled } }
        set { lock.withLock { enabled = newValue } }
    }
}