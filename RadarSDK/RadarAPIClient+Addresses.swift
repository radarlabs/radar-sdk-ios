//
//  RadarAPIClient+Addresses.swift
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import CoreLocation
import Foundation

extension RadarAPIClient {

    // MARK: - Autocomplete

    @objc(autocompleteQuery:near:layers:limit:country:completionHandler:)
    func autocomplete(  // swiftlint:disable:this function_parameter_count
        query: String,
        near: CLLocation?,
        layers: [String]?,
        limit: Int32,
        country: String?,
        completionHandler: @escaping RadarGeocodeAPICompletionHandler
    ) {
        autocomplete(
            query: query, near: near, layers: layers, limit: limit, country: country, mailable: false,
            sessionToken: nil, completionHandler: completionHandler)
    }

    @objc(autocompleteQuery:near:layers:limit:country:mailable:completionHandler:)
    func autocomplete(  // swiftlint:disable:this function_parameter_count
        query: String,
        near: CLLocation?,
        layers: [String]?,
        limit: Int32,
        country: String?,
        mailable: Bool,
        completionHandler: @escaping RadarGeocodeAPICompletionHandler
    ) {
        autocomplete(
            query: query, near: near, layers: layers, limit: limit, country: country, mailable: mailable,
            sessionToken: nil, completionHandler: completionHandler)
    }

    /// Pass a nil `sessionToken` to send none. `RadarAutocompleteSession` is the only caller that supplies one.
    @objc(autocompleteQuery:near:layers:limit:country:mailable:sessionToken:completionHandler:)
    func autocomplete(  // swiftlint:disable:this function_parameter_count
        query: String,
        near: CLLocation?,
        layers: [String]?,
        limit: Int32,
        country: String?,
        mailable: Bool,
        sessionToken: String?,
        completionHandler: @escaping RadarGeocodeAPICompletionHandler
    ) {
        guard let publishableKey = RadarSettings.publishableKey else {
            return completionHandler(.errorPublishableKey, nil, nil)
        }

        var queryString = "query=\(query)"
        if let near {
            queryString += String(format: "&near=%.06f,%.06f", near.coordinate.latitude, near.coordinate.longitude)
        }
        if let layers, !layers.isEmpty {
            queryString += "&layers=\(layers.joined(separator: ","))"
        }
        if limit != 0 {
            queryString += "&limit=\(min(limit, 100))"
        }
        if let country {
            queryString += "&country=\(country)"
        }
        if mailable {
            queryString += "&mailable=true"
        }
        if let sessionToken {
            queryString += "&sessionToken=\(sessionToken)"
        }

        let url = Self.encodedURL("\(RadarSettings.host)/v1/search/autocomplete?\(queryString)")
        apiHelper.request(
            withMethod: "GET", url: url, headers: Self.headers(publishableKey: publishableKey), params: nil,
            logPayload: true, completionHandler: Self.addressesCompletion(completionHandler))
    }

    /// Parses the addresses of a search or geocoding response.
    static func addressesCompletion(
        _ completionHandler: @escaping RadarGeocodeAPICompletionHandler
    ) -> RadarAPIHelper.Completion {
        return { status, res, _ in
            guard status == .success, let res else {
                return completionHandler(status, nil, nil)
            }

            if let addresses = res["addresses"].flatMap({ RadarAddress.addresses(fromObject: $0) }) {
                return completionHandler(.success, res, addresses)
            }

            completionHandler(.errorServer, nil, nil)
        }
    }

    /// Returns nil when the project doesn't enrich addresses, which the API answers with 204 and no body.
    func selectAutocompleteResult(_ resultId: String) async throws -> RadarAutocompleteEnrichedAddress? {
        guard !resultId.isEmpty else {
            throw RadarError(status: .errorBadRequest, message: "selectAddress() requires an address with a resultId")
        }

        let (data, response) = try await asyncAPIHelper.radarRequest(
            method: "POST", url: "search/autocomplete/select", body: ["resultId": resultId])

        try assertResponseCode(response.statusCode, data: data)

        guard !data.isEmpty else {
            return nil
        }
        let res = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return RadarAutocompleteEnrichedAddress(object: res?["address"])
    }
    // MARK: - Address validation

    func validateAddress(_ request: RadarValidateAddressRequest) async throws -> RadarValidateAddressResponse {
        var fields = [
            ("countryCode", request.countryCode),
            ("stateCode", request.stateCode),
            ("city", request.city),
            ("postalCode", request.postalCode),
        ]
        switch request.line {
        case let .streetAndNumber(street, number):
            fields += [("street", street), ("number", number)]
        case let .label(label):
            fields.append(("addressLabel", label))
        }

        if let (name, _) = fields.first(where: { $0.1.isEmpty }) {
            throw RadarError(status: .errorBadRequest, message: "validateAddress() requires \(name)")
        }

        var query = fields.map { URLQueryItem(name: $0.0, value: $0.1) }
        if let unit = request.unit, !unit.isEmpty {
            query.append(URLQueryItem(name: "unit", value: unit))
        }

        let (data, response) = try await asyncAPIHelper.radarRequest(method: "GET", url: "addresses/validate", query: query)

        try assertResponseCode(response.statusCode, data: data)

        guard let res = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let addressObj = res["address"],
            let address = RadarAddress(from: addressObj),
            let result = res["result"] as? [String: Any],
            let verificationStatus = result["verificationStatus"] as? String
        else {
            throw APIError(data: data, response: response, message: "Failed to parse validate address response")
        }

        return RadarValidateAddressResponse(
            address: address,
            verificationStatus: RadarAddress.addressVerificationStatus(for: verificationStatus)
        )
    }
}

/// The fields `/v1/addresses/validate` takes. The API accepts a street and number or an address label, but not both.
struct RadarValidateAddressRequest {
    enum Line {
        case streetAndNumber(street: String, number: String)
        case label(String)
    }

    let line: Line
    let unit: String?
    let city: String
    let stateCode: String
    let postalCode: String
    let countryCode: String

    init(line: Line, unit: String?, city: String, stateCode: String, postalCode: String, countryCode: String) {
        self.line = line
        self.unit = unit
        self.city = city
        self.stateCode = stateCode
        self.postalCode = postalCode
        self.countryCode = countryCode
    }

    /// Uses the address's street and number when both are set, and its label otherwise. Addresses from search and
    /// geocoding have all three.
    init(address: RadarAddress) {
        let line: Line
        if let street = address.street, let number = address.number, !street.isEmpty, !number.isEmpty {
            line = .streetAndNumber(street: street, number: number)
        } else {
            line = .label(address.addressLabel ?? "")
        }
        self.init(
            line: line,
            unit: address.unit,
            city: address.city ?? "",
            stateCode: address.stateCode ?? "",
            postalCode: address.postalCode ?? "",
            countryCode: address.countryCode ?? ""
        )
    }
}

struct RadarValidateAddressResponse: @unchecked Sendable {
    let address: RadarAddress
    let verificationStatus: RadarAddressVerificationStatus
}
