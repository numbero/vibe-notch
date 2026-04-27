//
//  Analytics.swift
//  ClaudeIsland
//
//  Thin gate over Mixpanel so call sites don't have to know about the
//  user's opt-out preference. When `AppSettings.analyticsEnabled == false`,
//  every method here is a no-op and Mixpanel is never initialized.
//

import Foundation
import Mixpanel
import os.log

enum Analytics {
    private static var initialized = false

    /// Initialize Mixpanel iff analytics are enabled. Safe to call multiple
    /// times — second call is a no-op once initialized.
    static func bootstrapIfEnabled(token: String, distinctId: String) {
        guard AppSettings.analyticsEnabled else {
            AppLogger.app.info("Analytics disabled by user setting")
            return
        }
        guard !initialized else { return }
        Mixpanel.initialize(token: token)
        Mixpanel.mainInstance().identify(distinctId: distinctId)
        initialized = true
    }

    static func track(_ event: String) {
        guard AppSettings.analyticsEnabled, initialized else { return }
        Mixpanel.mainInstance().track(event: event)
    }

    static func registerSuperProperties(_ properties: [String: MixpanelType]) {
        guard AppSettings.analyticsEnabled, initialized else { return }
        Mixpanel.mainInstance().registerSuperProperties(properties)
    }

    static func setPeopleProperties(_ properties: [String: MixpanelType]) {
        guard AppSettings.analyticsEnabled, initialized else { return }
        Mixpanel.mainInstance().people.set(properties: properties)
    }

    static func flush() {
        guard AppSettings.analyticsEnabled, initialized else { return }
        Mixpanel.mainInstance().flush()
    }
}
