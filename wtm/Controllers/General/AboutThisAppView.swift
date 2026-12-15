//
//  AboutThisAppView.swift
//  wtm?
//
//  Created by Matthew McDonnell on 6/5/26.
//

import SwiftUI
import StoreKit

struct AboutThisAppView: View {
    @Environment(\.explicitMode) private var explicit
    private static let tipProductID = "com.matthew.wtm.tipjar"
    private static let appleID = "1574130925"

    @State private var tipProduct: Product?
    @State private var didTip = false

    private var versionText: String {
        "app version \(UIApplication.appVersion()) (\(UIApplication.appBuild()))"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 8) {
                    Text("wtm?")
                        .font(.custom("SuperBasic-Bold", size: 100))
                        .foregroundStyle(Color("darkBlueOnLight"))
                    Text(versionText)
                        .font(.custom("SuperBasic-Regular", size: 15))
                        .foregroundStyle(Color("secondaryWhite"))
                }

                VStack(spacing: 8) {
                    Text(("created with haste by matt"))
                        .font(.custom("SuperBasic-Bold", size: 17))
                        .foregroundStyle(Color("secondaryWhite"))
                }

                Text("© 2026 matt mcdonnell.\nall rights reserved.")
                    .font(.custom("SuperBasic-Regular", size: 15))
                    .foregroundStyle(Color("secondaryWhite"))

                Spacer(minLength: 0)

                VStack(spacing: 6) {
                    Text(didTip
                         ? (explicit ? "you're actually kind of hot, believe it or not" : "you're pretty cool, believe it or not")
                         : ("help pay my rent"))
                        .font(.custom("SuperBasic-Bold", size: 15))
                        .foregroundStyle(didTip ? Color.green : Color("secondaryWhite"))
                    Button(action: tipTapped) {
                        Text("tip jar")
                            .font(.custom("SuperBasic-Bold", size: 20))
                            .foregroundStyle(.white)
                            .frame(width: 152, height: 61)
                            .background(Color("darkBlueOnLight"))
                            .clipShape(RoundedRectangle(cornerRadius: WTMLayout.cornerRadius))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }

                VStack(spacing: 6) {
                    Text((explicit ? "tell me how talented i am. lie if you have to." : "tell me how talented i am!"))
                        .font(.custom("SuperBasic-Bold", size: 15))
                        .foregroundStyle(Color("secondaryWhite"))
                    Button(action: reviewTapped) {
                        Text("write a review")
                            .font(.custom("SuperBasic-Bold", size: 20))
                            .foregroundStyle(.white)
                            .frame(width: 217, height: 61)
                            .background(Color("darkBlueOnLight"))
                            .clipShape(RoundedRectangle(cornerRadius: WTMLayout.cornerRadius))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }

                Text("fonts licensed from big cat creative")
                    .font(.custom("SuperBasic-Thin", size: 11))
                    .foregroundStyle(Color("secondaryWhite"))
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity)
        }
        .background(Color.wtmLightBlue)
        .scrollBounceBehavior(.basedOnSize)
        .task {
            await loadTipProduct()
        }
    }

    private func tipTapped() {
        guard let tipProduct, AppStore.canMakePayments else { return }
        Task { await purchase(tipProduct) }
    }

    private func reviewTapped() {
        guard let url = URL(string: "https://itunes.apple.com/app/id\(Self.appleID)?action=write-review") else { return }
        UIApplication.shared.open(url)
    }

    private func loadTipProduct() async {
        do {
            let products = try await Product.products(for: [Self.tipProductID])
            tipProduct = products.first
        } catch {
            print("Failed to load tip product: \(error)")
        }
    }

    @MainActor
    private func purchase(_ product: Product) async {
        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                if case .verified(let transaction) = verification {
                    await transaction.finish()
                    didTip = true
                    await recordTip()
                }
            case .userCancelled, .pending:
                break
            @unknown default:
                break
            }
        } catch {
            print("Purchase failed: \(error)")
        }
    }

    /// Adds a star to the tipper's profile.
    ///
    /// Best effort: the money has already changed hands by the time this runs,
    /// so a write that fails mustn't be reported as a failed tip. The local
    /// count goes up first so the star is there the moment they go and look,
    /// then the server's total replaces the guess.
    @MainActor
    private func recordTip() async {
        guard let uid = SecureStorage.uid else { return }

        let defaults = UserDefaults.standard
        defaults.set(ProfileSyncManager.localTipCount + 1, forKey: ProfileSyncManager.tipCountKey)

        do {
            let total = try await DatabaseManager.shared.recordTip(uid: uid)
            defaults.set(total, forKey: ProfileSyncManager.tipCountKey)
        } catch {
            Log.database.error("couldn't record the tip: \(error.localizedDescription, privacy: .public)")
        }
    }
}

#Preview {
    NavigationStack {
        AboutThisAppView()
    }
}
