//
//  RadarInAppMessage.swift
//  RadarSDK
//
//  Copyright © 2025 Radar Labs, Inc. All rights reserved.
//

import Foundation
import UIKit

// Older Swift apps use this name to access the message fields.
public typealias RadarInAppMessage_Swift = RadarInAppMessage  // swiftlint:disable:this type_name

@objc(RadarInAppMessage) @objcMembers
public final class RadarInAppMessage: NSObject {
    public struct Text: Sendable {
        public var text: String
        public var color: UIColor
    }

    public struct Button: Sendable {
        public var text: String
        public var color: UIColor
        public var backgroundColor: UIColor
        public var deepLink: String?
    }

    public struct Image: Sendable {
        public var name: String
        public var url: String
    }

    public var title: Text { didSet { isEmpty = false } }
    public var body: Text { didSet { isEmpty = false } }
    public var button: Button? { didSet { isEmpty = false } }
    public var image: Image? { didSet { isEmpty = false } }
    // The old Objective-C header did not declare this property, so keep it out of the Objective-C API.
    @nonobjc public var metadata: [String: Sendable] { didSet { isEmpty = false } }

    // The old base class returned an empty dictionary for a message made with init(). A change to any
    // field clears this flag, because an app that fills in the message expects the SDK to show it.
    private(set) var isEmpty = false

    public override convenience init() {
        // Black, not clear, so the text is visible when an app sets only the text.
        let empty = Text(text: "", color: .black)
        self.init(title: empty, body: empty, button: nil, image: nil, metadata: [:])
        isEmpty = true
    }

    public init(title: Text, body: Text, button: Button?, image: Image?, metadata: [String: Sendable]) {
        self.title = title
        self.body = body
        self.button = button
        self.image = image
        self.metadata = metadata
    }

    public static func fromDictionary(_ dict: [String: Any]) -> RadarInAppMessage? {
        // required fields
        guard let title = Text.fromDictionary(dict: dict["title"]),
            let body = Text.fromDictionary(dict: dict["body"])
        else {
            return nil
        }
        // optional fields
        let button = Button.fromDictionary(dict: dict["button"])
        let image = Image.fromDictionary(dict: dict["image"])
        let metadata = dict["metadata"] as? [String: Sendable] ?? [:]

        return RadarInAppMessage(
            title: title, body: body, button: button, image: image, metadata: metadata
        )
    }

    public static func fromArray(_ array: Any) -> [RadarInAppMessage] {
        guard let array = array as? [[String: Any]] else {
            return []
        }
        return array.compactMap(RadarInAppMessage.fromDictionary)
    }

    public func toDictionary() -> [String: Any] {
        guard !isEmpty else { return [:] }
        var dict = [
            "title": title.toDictionary(),
            "body": body.toDictionary(),
            "metadata": metadata,
        ]
        if let button = button {
            dict["button"] = button.toDictionary()
        }
        if let image = image {
            dict["image"] = image.toDictionary()
        }
        return dict
    }

    // The old Objective-C header did not declare this method, so keep it out of the Objective-C API.
    @nonobjc public static func toDictionary(_ message: RadarInAppMessage) -> [String: Any] {
        message.toDictionary()
    }
}

// constructors
func uiColorFromString(_ string: String?) -> UIColor? {
    guard var colorString = string else { return nil }
    if colorString.hasPrefix("#") {
        colorString.removeFirst()
    }
    guard let colorValue = Int(colorString, radix: 16) else { return nil }
    return UIColor(
        red: CGFloat((colorValue >> 16) & 0xff) / 0xff,
        green: CGFloat((colorValue >> 8) & 0xff) / 0xff,
        blue: CGFloat(colorValue & 0xff) / 0xff,
        alpha: 1.0
    )
}

func uiColorToString(_ color: UIColor) -> String {
    var r: CGFloat = 0
    var g: CGFloat = 0
    var b: CGFloat = 0
    var a: CGFloat = 0
    color.getRed(&r, green: &g, blue: &b, alpha: &a)
    let intR = Int(r * 0xff)
    let intG = Int(g * 0xff)
    let intB = Int(b * 0xff)
    return String(format: "#%02x%02x%02x", intR, intG, intB)
}

extension RadarInAppMessage.Text {
    static func fromDictionary(dict: Any?) -> RadarInAppMessage.Text? {
        guard let dict = dict as? [String: String],
            let text = dict["text"],
            let color = uiColorFromString(dict["color"])
        else {
            return nil
        }

        return RadarInAppMessage.Text(
            text: text,
            color: color
        )
    }

    func toDictionary() -> [String: String] {
        return [
            "text": text,
            "color": uiColorToString(color),
        ]
    }
}

extension RadarInAppMessage.Button {
    static func fromDictionary(dict: Any?) -> RadarInAppMessage.Button? {
        guard let dict = dict as? [String: String?],
            let text = dict["text"] ?? nil,
            let color = uiColorFromString(dict["color"] ?? nil),
            let backgroundColor = uiColorFromString(dict["backgroundColor"] ?? nil)
        else {
            return nil
        }
        let deepLink = dict["deepLink"] ?? nil

        return RadarInAppMessage.Button(
            text: text, color: color, backgroundColor: backgroundColor, deepLink: deepLink
        )
    }

    func toDictionary() -> [String: String] {
        var dict = [
            "text": text,
            "color": uiColorToString(color),
            "backgroundColor": uiColorToString(backgroundColor),
        ]
        if deepLink != nil {
            dict["deepLink"] = deepLink
        }
        return dict
    }
}

extension RadarInAppMessage.Image {
    static func fromDictionary(dict: Any?) -> RadarInAppMessage.Image? {
        guard let dict = dict as? [String: String],
            let name = dict["name"],
            let url = dict["url"]
        else {
            return nil
        }

        return RadarInAppMessage.Image(
            name: name, url: url
        )
    }

    func toDictionary() -> [String: String] {
        return [
            "name": name,
            "url": url,
        ]
    }
}
