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
    
    init(name: String, phoneNumber: String, uid: String, fcmToken: String, status: String, substatus: String, profileImageURL: String, joinedTime: String, explicit: Bool = false, tips: Int = 0) {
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
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try container.decode(String.self, forKey: .name)
        self.phoneNumber = try container.decode(String.self, forKey: .phoneNumber)
        self.uid = try container.decode(String.self, forKey: .uid)
        self.fcmToken = try container.decode(String.self, forKey: .fcmToken)
        self.status = try container.decode(String.self, forKey: .status)
        self.substatus = try container.decode(String.self, forKey: .substatus)
        self.profileImageURL = (try? container.decode(String.self, forKey: .profileImageURL)) ?? "no url"
        self.joinedTime = try container.decode(String.self, forKey: .joinedTime)
        self.explicit = (try? container.decode(Bool.self, forKey: .explicit)) ?? false
        // Absent on every account that predates the tip jar, and on everyone
        // who simply hasn't tipped.
        self.tips = (try? container.decode(Int.self, forKey: .tips)) ?? 0
    }
}

extension User: Equatable {
    static func == (lhs: User, rhs: User) -> Bool {
        return lhs.phoneNumber == rhs.phoneNumber
    }
}
