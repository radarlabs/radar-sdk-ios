//
//  RadarSettingsTest.swift
//  RadarSDK
//
//  Copyright © 2025 Radar Labs, Inc. All rights reserved.
//

import Foundation
import SwiftUI
import Testing

@testable import RadarSDK

// These tests clear every `radar-` key in `UserDefaults.standard`, including the publishable key,
// so they must not run alongside other suites that use Radar settings.
extension RadarSerializedTests {
    @Suite(.serialized)
    actor RadarSettingsTest {

        func clearUserDefaults(_ suite: String?) {
            guard let userDefaults = UserDefaults(suiteName: suite) else {
                return
            }
            userDefaults.dictionaryRepresentation().forEach { key, _ in
                if key.starts(with: "radar-") {
                    userDefaults.removeObject(forKey: key)
                }
            }
        }

        func clearSdkConfiguration() {
            clearUserDefaults(nil)
            RadarSettings.sdkConfiguration = nil
        }

        @Test("Clones to new UserDefaults on setAppGroup")
        func clonesToNewUserdefaultOnSetAppGroup() {
            clearUserDefaults(nil)
            clearUserDefaults("test.app.group")

            let appGroupDefaults = UserDefaults(suiteName: "test.app.group")!

            #expect(RadarSettings.userId == nil)
            #expect(appGroupDefaults.string(forKey: "radar-userId") == nil)

            RadarSettings.userId = "test"

            #expect(RadarSettings.userId == "test")
            #expect(appGroupDefaults.string(forKey: "radar-userId") == nil)

            RadarSettings.setAppGroup("test.app.group")

            #expect(RadarSettings.userId == "test")
            #expect(UserDefaults(suiteName: "test.app.group")?.string(forKey: "radar-userId") == "test")
        }

        @Test("Does not re-clone if the target app group is already initialized")
        func noRepeatedClones() {
            clearUserDefaults(nil)
            clearUserDefaults("test.app.group")

            let appGroupDefaults = UserDefaults(suiteName: "test.app.group")!

            #expect(RadarSettings.userId == nil)

            RadarSettings.userId = "test"
            RadarSettings.setAppGroup("test.app.group")

            // simulate initialization from an app extension, which starts off with UserDefault.standard as empty
            clearUserDefaults(nil)

            RadarUserDefaults.userDefaults = UserDefaults.standard

            #expect(RadarSettings.userId == nil)
            #expect(RadarSettings.getAppGroup() == nil)

            #expect(appGroupDefaults.string(forKey: "radar-userId") == "test")
            #expect(appGroupDefaults.string(forKey: "radar-appGroup") == "test.app.group")

            RadarSettings.setAppGroup("test.app.group")

            #expect(appGroupDefaults.string(forKey: "radar-userId") == "test")
            #expect(appGroupDefaults.string(forKey: "radar-appGroup") == "test.app.group")
            #expect(UserDefaults.standard.string(forKey: "radar-userId") == nil)
            #expect(UserDefaults.standard.string(forKey: "radar-appGroup") == "test.app.group")

            #expect(RadarSettings.userId == "test")
            #expect(RadarSettings.getAppGroup() == "test.app.group")

            RadarSettings.userId = "updated"

            #expect(RadarSettings.userId == "updated")
            #expect(appGroupDefaults.string(forKey: "radar-userId") == "updated")
        }

        @Test("Can go back to standard user defaults by setting app group to nil")
        func canGoBackToStandardUserDefaults() {
            clearUserDefaults(nil)
            clearUserDefaults("test.app.group")

            let appGroupDefaults = UserDefaults(suiteName: "test.app.group")!

            RadarSettings.userId = "test"
            RadarSettings.setAppGroup("test.app.group")

            #expect(RadarSettings.userId == "test")
            #expect(appGroupDefaults.string(forKey: "radar-userId") == "test")
            #expect(appGroupDefaults.string(forKey: "radar-appGroup") == "test.app.group")

            RadarSettings.userId = "updated"

            RadarSettings.setAppGroup(nil)

            #expect(RadarSettings.userId == "updated")
            #expect(UserDefaults.standard.string(forKey: "radar-userId") == "updated")
            #expect(UserDefaults.standard.string(forKey: "radar-appGroup") == nil)

            RadarSettings.userId = "more-updated"
            RadarSettings.setAppGroup("test.app.group")

            #expect(RadarSettings.userId == "more-updated")
            #expect(appGroupDefaults.string(forKey: "radar-userId") == "more-updated")
            #expect(UserDefaults.standard.string(forKey: "radar-appGroup") == "test.app.group")
            #expect(appGroupDefaults.string(forKey: "radar-appGroup") == "test.app.group")
        }

        @Test("RadarSdkConfiguration handles useSwiftLocationManagerV2")
        func sdkConfigurationHandlesUseSwiftLocationManager() {
            let defaultConfiguration = RadarSdkConfiguration(dict: nil)
            let enabledConfiguration = RadarSdkConfiguration(dict: [
                "useSwiftLocationManagerV2": true
            ])

            #expect(defaultConfiguration.useSwiftLocationManagerV2 == false)
            #expect(enabledConfiguration.useSwiftLocationManagerV2 == true)
            #expect(enabledConfiguration.dictionaryValue()["useSwiftLocationManagerV2"] as? Bool == true)
        }

        @Test("RadarSdkConfiguration ignores the old useSwiftLocationManager key")
        func sdkConfigurationIgnoresOldUseSwiftLocationManagerKey() {
            let configuration = RadarSdkConfiguration(dict: ["useSwiftLocationManager": true])

            #expect(configuration.useSwiftLocationManagerV2 == false)
        }

        @Test("RadarSettings persists sdkConfiguration useSwiftLocationManagerV2")
        func radarSettingsPersistsSdkConfigurationUseSwiftLocationManager() {
            clearSdkConfiguration()
            defer {
                clearSdkConfiguration()
            }

            RadarSettings.sdkConfiguration = RadarSdkConfiguration(dict: [
                "useSwiftLocationManagerV2": true
            ])

            #expect(RadarSettings.sdkConfiguration?.useSwiftLocationManagerV2 == true)
        }
    }
}
