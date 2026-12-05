//
//  PockKitShim.swift
//  Compile-time only module stub: exactly the PKWidget surface of Pock 0.9.0.
//  At RUNTIME the real PockKit.framework (bundled in the widget) provides the
//  protocol; @objc name "PKWidget" binds this declaration to the live one.
//

import Foundation
import AppKit

@objc (PKWidget) public protocol PKWidget: AnyObject {
    @available(*, deprecated, message: "Retrieved from bundle Info.plist (CFBundleIdentifier)")
    static var identifier: String { get }
    var customizationLabel: String { get set }
    var view: NSView! { get set }

    init()
    @objc optional func viewWillAppear()
    @objc optional func viewDidAppear()
    @objc optional func viewWillDisappear()
    @objc optional func viewDidDisappear()
}
