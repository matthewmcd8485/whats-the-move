//
//  NotificationTitle.swift
//  wtm?
//
//  Created by Matthew McDonnell on 6/28/21.
//
//  The activity attached to a bored request. The raw value is the phrase that
//  appears in the push ("<name> wants to get coffee"), which is also what gets
//  written to Firestore.
//
//  This used to be three parallel lists kept in sync by hand: the cases here,
//  `PickerData.collectionViewData` for the grid labels, `CategoryImages` for the
//  tile artwork, and an `init?(integer:)` mapping grid positions onto cases —
//  whose order already disagreed with the declaration order. Label and image
//  now hang off the case, so there's one list and nothing to keep aligned.
//

import Foundation

public enum NotificationTitle: String, CaseIterable, Identifiable, Sendable {
    case coffeeDate = "wants to get coffee"
    case chill = "wants to chill"
    case cityTrip = "wants to go downtown"
    case dateNight = "wants a kiss"
    case driveAround = "wants to drive around"
    case drink = "wants to get drunk"
    case drugs = "wants to do drugs"
    case getFood = "is hungry"
    case getIceCream = "wants ice cream"
    case goOutdoors = "wants to go outside"
    case goToMall = "wants to go to the mall"
    case goToStore = "wants to go to the store"
    case goSwimming = "wants to go swimming"
    case iceSkating = "wants to go ice skating"
    case idk = "is bored"
    case leaveTheCountry = "wants to flee the country"
    case parkour = "wants to do parkour"
    case playWithDog = "wants to play with a dog"
    case sexyTime = "wants to get it on with you"
    case sleepover = "wants to sleep with you"
    case sitAndStare = "wants to stare at you"
    case sports = "wants to play sports"
    case studyTime = "wants to study"
    case watchMovie = "wants to watch a movie"
    case workout = "wants to workout"

    public var id: String { rawValue }

    /// Only offered on the activity picker with explicit mode on. Anyone can
    /// still receive one, but with explicit mode off it arrives disguised (see
    /// `censoredPhrase`) and stays blurred until they opt in or opt out.
    /// Must match `EXPLICIT_ONLY_ACTIVITIES` in `functions/index.js`.
    public var isExplicitOnly: Bool {
        switch self {
        case .drink, .drugs, .sexyTime: true
        default: false
        }
    }

    /// What an explicit-only activity reads as to someone without explicit
    /// mode, in the app and in the push. Must match the server's copy.
    public static let censoredPhrase = "wants to do something naughty"

    /// Whether a request with this stored activity string should be hidden
    /// from someone who has explicit mode off.
    public static func isHidden(activity: String, explicit: Bool) -> Bool {
        !explicit && (NotificationTitle(rawValue: activity)?.isExplicitOnly ?? false)
    }

    /// The activity phrase as this person should see it.
    public static func shown(activity: String, explicit: Bool) -> String {
        isHidden(activity: activity, explicit: explicit) ? censoredPhrase : activity
    }

    /// The activities the picker should offer right now.
    public static func offered(explicit: Bool) -> [NotificationTitle] {
        allCases.filter { explicit || !$0.isExplicitOnly }
    }

    /// Label shown on the activity picker tile.
    public var label: String {
        switch self {
        case .coffeeDate: "coffee date"
        case .chill: "chill"
        case .cityTrip: "city trip"
        case .dateNight: "date night"
        case .driveAround: "drive around"
        case .drink: "drink"
        case .drugs: "drugs"
        case .getFood: "get food"
        case .getIceCream: "get ice cream"
        case .goOutdoors: "go outdoors"
        case .goToMall: "go to the mall"
        case .goToStore: "go to the store"
        case .goSwimming: "go swimming"
        case .iceSkating: "ice skating"
        case .idk: "idk"
        case .leaveTheCountry: "leave the country"
        case .parkour: "parkour"
        case .playWithDog: "play with dog"
        case .sexyTime: "sexy time"
        case .sleepover: "sleepover"
        case .sitAndStare: "sit and stare at each other"
        case .sports: "sports"
        case .studyTime: "study time"
        case .watchMovie: "watch a movie"
        case .workout: "workout"
        }
    }

    /// Asset name for the tile artwork and the request background.
    public var imageName: String {
        switch self {
        case .coffeeDate: "coffee"
        case .chill: "chill"
        case .cityTrip: "city"
        case .dateNight: "date night"
        case .driveAround: "drive"
        case .drink: "drunk"
        case .drugs: "drugs"
        case .getFood: "food"
        case .getIceCream: "ice cream"
        case .goOutdoors: "outdoors"
        case .goToMall: "mall"
        case .goToStore: "store"
        case .goSwimming: "swimming"
        case .iceSkating: "ice skating"
        case .idk: "idk"
        case .leaveTheCountry: "flee"
        case .parkour: "parkour"
        case .playWithDog: "dog"
        case .sexyTime: "sexy"
        case .sleepover: "sleepover"
        case .sitAndStare: "stare"
        case .sports: "sports"
        case .studyTime: "study"
        case .watchMovie: "movie"
        case .workout: "workout"
        }
    }
}
