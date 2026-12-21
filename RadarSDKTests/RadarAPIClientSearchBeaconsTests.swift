//
//  RadarAPIClientSearchBeaconsTests.swift
//  RadarSDKTests
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import CoreLocation
import Testing

@testable import RadarSDK

extension RadarSerializedTests {

    @Suite("RadarAPIClient searchBeacons")
    struct RadarAPIClientSearchBeaconsTests {

        private static let location = CLLocation(latitude: 43.03, longitude: -87.93)

        private static func isSearchBeacons(_ request: URLRequest) -> Bool {
            request.url?.path == "/v1/search/beacons"
        }

        @Test("searchBeacons returns beacons and meta beacon UUIDs")
        func searchBeacons_success_parsesBeaconsAndUUIDs() async throws {
            let session = MockURLSession()
            session.on(
                Self.isSearchBeacons,
                [
                    "meta": ["code": 200, "settings": ["beacons": ["uuids": ["2F234454-CF6D-4A0F-ADF2-F4911BA9FFA6", ""]]]],
                    "beacons": [
                        [
                            "_id": "beacon-1", "type": "ibeacon", "uuid": "2F234454-CF6D-4A0F-ADF2-F4911BA9FFA6",
                            "major": "1", "minor": "2",
                        ]
                    ],
                ],
                statusCode: 200
            )

            Radar.initialize(publishableKey: "prj_test_pk_radar_sdk_ios")
            let apiClient = RadarAPIClient(apiHelper: RadarAPIHelper(session: session))

            let response = try await apiClient.searchBeacons(near: Self.location, radius: 1000, limit: 10)

            #expect(response.beacons.map { $0.id } == ["beacon-1"])
            #expect(response.uuids == ["2F234454-CF6D-4A0F-ADF2-F4911BA9FFA6"])
        }

        @Test("both beacon searches keep nonempty strings in a mixed UUID list")
        func mixedUUIDs() async throws {
            let previous = RadarSettings.beaconUUIDs
            defer { RadarSettings.beaconUUIDs = previous }
            let uuid = "2F234454-CF6D-4A0F-ADF2-F4911BA9FFA6"
            let values: [Any] = [uuid, 42, ""]
            let body: [String: Any] = ["meta": ["code": 200, "settings": ["beacons": ["uuids": values]]], "beacons": []]
            let session = MockURLSession()
            session.on(Self.isSearchBeacons, body, statusCode: 200)
            Radar.initialize(publishableKey: "prj_test_pk_radar_sdk_ios")
            let client = RadarAPIClient(apiHelper: RadarAPIHelper(session: session))
            let helper = RadarAPIHelperMock()
            helper.mockResponse = body
            client.apiHelper = helper

            let response = try await client.searchBeacons(near: Self.location, radius: 1000, limit: 500)
            #expect(response.uuids == [uuid])
            #expect(RadarSettings.beaconUUIDs == [uuid])

            RadarSettings.beaconUUIDs = nil
            let result = await awaitCompletion { resume in
                client.searchBeacons(near: Self.location, radius: 1000, limit: 500) { _, _, _, uuids in
                    resume(uuids)
                }
            }
            #expect(result == [uuid])
            #expect(RadarSettings.beaconUUIDs == [uuid])
            #expect(helper.lastUrl?.hasSuffix("near=43.030000,-87.930000&radius=1000&limit=100&type=ibeacon") == true)
        }

        @Test("searchBeacons only requests iBeacons")
        func searchBeacons_requestsOnlyIBeacons() async throws {
            let session = MockURLSession()
            session.on(
                { request in
                    Self.isSearchBeacons(request)
                        && URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?
                            .contains(URLQueryItem(name: "type", value: "ibeacon")) == true
                },
                ["meta": ["code": 200], "beacons": []],
                statusCode: 200
            )

            Radar.initialize(publishableKey: "prj_test_pk_radar_sdk_ios")
            let apiClient = RadarAPIClient(apiHelper: RadarAPIHelper(session: session))

            let response = try await apiClient.searchBeacons(near: Self.location, radius: 1000, limit: 10)

            #expect(response.beacons.isEmpty)
        }

        @Test("searchBeacons keeps valid beacons when another beacon can't be decoded")
        func searchBeacons_undecodableBeacon_keepsOthers() async throws {
            let session = MockURLSession()
            session.on(
                Self.isSearchBeacons,
                [
                    "meta": ["code": 200],
                    "beacons": [
                        ["_id": "eddystone-1", "type": "eddystone", "uid": "2F234454CF6D4A0FADF2", "instance": "000000000001"],
                        [
                            "_id": "beacon-1", "type": "ibeacon", "uuid": "2F234454-CF6D-4A0F-ADF2-F4911BA9FFA6",
                            "major": "1", "minor": "2",
                        ],
                    ],
                ],
                statusCode: 200
            )

            Radar.initialize(publishableKey: "prj_test_pk_radar_sdk_ios")
            let apiClient = RadarAPIClient(apiHelper: RadarAPIHelper(session: session))

            let response = try await apiClient.searchBeacons(near: Self.location, radius: 1000, limit: 10)

            #expect(response.beacons.map { $0.id } == ["beacon-1"])
        }

        @Test("searchBeacons throws bad request on a 400 instead of returning no beacons")
        func searchBeacons_badRequest_throws() async throws {
            let session = MockURLSession()
            session.on(
                Self.isSearchBeacons,
                ["meta": ["code": 400, "error": "Bad request"]],
                statusCode: 400
            )

            Radar.initialize(publishableKey: "prj_test_pk_radar_sdk_ios")
            let apiClient = RadarAPIClient(apiHelper: RadarAPIHelper(session: session))

            let error = await #expect(throws: RadarError.self) {
                _ = try await apiClient.searchBeacons(near: Self.location, radius: 1000, limit: 10)
            }
            #expect(error?.status == RadarStatus.errorBadRequest)
        }
    }
}
