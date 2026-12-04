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

        @Test("RadarSdkConfiguration turns on the Swift location manager when no key is sent")
        func sdkConfigurationUsesSwiftLocationManagerByDefault() {
            #expect(RadarSdkConfiguration(dict: nil).useSwiftLocationManager == true)
            #expect(RadarSdkConfiguration(dict: [:]).useSwiftLocationManager == true)
        }

        @Test("RadarSdkConfiguration turns off the Swift location manager when disableSwiftLocationManager is true")
        func sdkConfigurationDisableSwiftLocationManager() {
            let disabled = RadarSdkConfiguration(dict: ["disableSwiftLocationManager": true])
            let notDisabled = RadarSdkConfiguration(dict: ["disableSwiftLocationManager": false])

            #expect(disabled.useSwiftLocationManager == false)
            #expect(notDisabled.useSwiftLocationManager == true)
        }

        @Test("RadarSdkConfiguration ignores the old useSwiftLocationManager key")
        func sdkConfigurationIgnoresOldUseSwiftLocationManagerKey() {
            let oldKeyOff = RadarSdkConfiguration(dict: ["useSwiftLocationManager": false])
            let killSwitchWins = RadarSdkConfiguration(dict: [
                "useSwiftLocationManager": true,
                "disableSwiftLocationManager": true,
            ])

            #expect(oldKeyOff.useSwiftLocationManager == true)
            #expect(killSwitchWins.useSwiftLocationManager == false)
        }

        @Test("RadarSdkConfiguration keeps disableSwiftLocationManager through dictionaryValue", arguments: [true, false])
        func sdkConfigurationRoundTripsDisableSwiftLocationManager(disable: Bool) {
            let configuration = RadarSdkConfiguration(dict: ["disableSwiftLocationManager": disable])
            let roundTripped = RadarSdkConfiguration(dict: configuration.dictionaryValue())

            #expect(roundTripped.useSwiftLocationManager == !disable)
        }

        @Test("RadarSdkConfiguration built without a dictionary writes disableSwiftLocationManager")
        func sdkConfigurationWithoutDictWritesDisableSwiftLocationManager() {
            let dictionary = RadarSdkConfiguration(dict: nil).dictionaryValue()

            #expect(dictionary["disableSwiftLocationManager"] as? Bool == false)
            #expect(dictionary["useSwiftLocationManager"] == nil)
            #expect(RadarSdkConfiguration(dict: dictionary).useSwiftLocationManager == true)
        }

        @Test("RadarSettings persists sdkConfiguration disableSwiftLocationManager", arguments: [true, false])
        func radarSettingsPersistsSdkConfigurationDisableSwiftLocationManager(disable: Bool) {
            clearSdkConfiguration()
            defer {
                clearSdkConfiguration()
            }

            RadarSettings.sdkConfiguration = RadarSdkConfiguration(dict: [
                "disableSwiftLocationManager": disable
            ])

            #expect(RadarSettings.sdkConfiguration?.useSwiftLocationManager == !disable)
        }
    }
}
