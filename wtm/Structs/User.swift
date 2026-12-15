//
//  User.swift
//  wtm?
//
//  Created by Matthew McDonnell on 5/31/21.
//

import Foundation

struct User: Codable {
    
    let name: String
    let phoneNumber: String
    let uid: String
    let fcmToken: String
    let status: String
    let substatus: String
    let profileImageURL: String
    let joinedTime: String
    let explicit: Bool
    /// How many times this person has tipped. Drawn as stars on their profile.
    let tips: Int
    /// Their handle, without the "@". Nil until they pick one.
    let handle: String?
    
    init(name: String, phoneNumber: String, uid: String, fcmToken: String, status: String, substatus: String, profileImageURL: String, joinedTime: String, explicit: Bool = false, tips: Int = 0, handle: String? = nil) {
        self.name = name
        self.phoneNumber = phoneNumber
        self.uid = uid
        self.fcmToken = fcmToken
        self.status = status
        self.substatus = substatus
        self.profileImageURL = profileImageURL
        self.joinedTime = joinedTime
        self.explicit = explicit
        self.tips = tips
        self.handle = handle
    }
    
    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case phoneNumber = "Phone Number"
        case uid = "User Identifier"
        case fcmToken = "FCM Token"
        case status = "Status"
        case substatus = "Substatus"
        case profileImageURL = "Profile Image URL"
        case joinedTime = "Joined"
        case explicit = "Explicit"
        case tips = "Tips"
        case handle = "Handle"
    }
    
    /// Read but never written back through `Codable`, so it stays out of
    /// `CodingKeys` and the synthesized encoder.
    private enum StatusFlagKeys: String, CodingKey {
        case customStatus = "Custom Status"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try container.decode(String.self, forKey: .name)
        self.phoneNumber = try container.decode(String.self, forKey: .phoneNumber)
        self.uid = try container.decode(String.self, forKey: .uid)
        self.fcmToken = try container.decode(String.self, forKey: .fcmToken)
        // A custom status is stored as "busy" for older builds' sake, with a
        // flag beside it; fold the two back into "custom" here so nothing
        // downstream has to know about the workaround.
        let storedStatus = try container.decode(String.self, forKey: .status)
        let flags = try decoder.container(keyedBy: StatusFlagKeys.self)
        let isCustom = (try? flags.decode(Bool.self, forKey: .customStatus)) ?? false
        // Only honoured alongside the "busy" stand-in: an older build on a
        // second device writes `Status` without clearing the flag, and its
        // choice should win.
        self.status = isCustom && storedStatus == Status.busy.rawValue ? Status.custom.rawValue : storedStatus
        self.substatus = try container.decode(String.self, forKey: .substatus)
        self.profileImageURL = (try? container.decode(String.self, forKey: .profileImageURL)) ?? "no url"
        self.joinedTime = try container.decode(String.self, forKey: .joinedTime)
        self.explicit = (try? container.decode(Bool.self, forKey: .explicit)) ?? false
        // Absent on every account that predates the tip jar, and on everyone
        // who simply hasn't tipped.
        self.tips = (try? container.decode(Int.self, forKey: .tips)) ?? 0
        // Absent until someone picks one, and on every account from before
        // handles existed. An empty string is treated the same way.
        let handle = try? container.decode(String.self, forKey: .handle)
        self.handle = handle?.isEmpty == false ? handle : nil
    }
}

extension User: Equatable {
    static func == (lhs: User, rhs: User) -> Bool {
        return lhs.phoneNumber == rhs.phoneNumber
    }
}
