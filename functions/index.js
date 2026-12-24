/**
 * wtm? — Firebase Cloud Functions
 *
 * Two push fan-outs, both on `bored requests/{requestId}`:
 *
 * - `fanOutBoredRequest` (document create) — someone is bored. Goes to every
 *   group member except the initiator, carries the activity artwork, and offers
 *   the reply buttons on the "CustomPush" category.
 *
 * - `fanOutBoredResponse` (document update) — someone answered. Goes to the rest
 *   of the group, including the initiator, who is the person actually waiting
 *   to hear. This restores the client-side fan-out that
 *   `BoredRequestResponseViewController.notifyFriends` used to do before the
 *   SwiftUI migration, which left the message-composing behind with a note that
 *   it needed a trigger on response updates. This is that trigger; the wording
 *   is carried over verbatim.
 *
 * Both skip blocked pairs (either direction), anyone whose Status is
 * "do not disturb", and dead device tokens — which get cleared as they're found.
 *
 * Requests used to live at `friend groups/{groupId}/bored requests/{requestId}`,
 * which meant the app could only ask "what's open for me" one group at a time —
 * one query per group, including every 1:1 "direct" group it had ever created.
 * They're now top-level and carry their own `Recipients` array, so that became
 * a single `array-contains` query. The group id is still on the document, which
 * is how the response push still finds the group's name.
 *
 * Also here:
 *
 * - `findUsersByPhone` (callable) — matches phone numbers against accounts
 *   server-side. The app used to download the entire `users` collection and
 *   match locally, which read every account in the database on every contact
 *   import; the security rules now refuse to enumerate `users` at all.
 *
 * - `setHandle` (callable) — claims, changes or drops a handle. The only
 *   way one gets written: the rules refuse `Handle` from the app, so the
 *   blocked-words and uniqueness checks here can't be skipped.
 *
 * - `deleteEmptyGroup` (group update) — once the last member leaves a group,
 *   deletes it and every bored request sent to it.
 *
 * - `deleteRequestImage` (request delete) — once the last request using a
 *   custom request's photo is gone (usually to the TTL policy), deletes the
 *   photo from Storage.
 *
 * - `deleteUserFiles` (Auth user delete) — removes a deleted account's
 *   profile picture and custom request photos from Storage.
 */

const { initializeApp } = require("firebase-admin/app");
const { getFirestore, FieldValue } = require("firebase-admin/firestore");
const { getMessaging } = require("firebase-admin/messaging");
const { getStorage } = require("firebase-admin/storage");
const {
  onDocumentCreated,
  onDocumentUpdated,
  onDocumentDeleted,
  onDocumentUpdatedWithAuthContext,
} = require("firebase-functions/v2/firestore");
// Auth deletion triggers only exist in the v1 API; v2 has blocking functions
// for sign-up and sign-in but nothing that fires on delete.
const functionsV1 = require("firebase-functions/v1");
const { onCall, HttpsError } = require("firebase-functions/v2/https");
const { logger } = require("firebase-functions/v2");
const { isExplicit: isExplicitText } = require("./profanity");
const { normalizeHandle, handleProblem } = require("./handles");

initializeApp();

const REGION = "us-central1";

/** Firestore caps `in` and `array-contains-any` filters at 30 values. */
const IN_FILTER_LIMIT = 30;

// Firestore collection / field names — keep in sync with FirestoreKeys.swift
const COLLECTIONS = {
  users: "users",
  friendGroups: "friend groups",
  boredRequests: "bored requests",
  blockedUsers: "blocked users",
  // One document per claimed handle, named after it. The name is what makes
  // a handle unique.
  handles: "handles",
};

// Requests are top-level now, so this is a one-segment path rather than the
// `friend groups/{groupId}/bored requests/{requestId}` it used to be — which
// is why the handlers read the group id off the document instead of the
// wildcards.
const REQUEST_DOCUMENT = `${COLLECTIONS.boredRequests}/{requestId}`;

const REQUEST_FIELDS = {
  requestIdentifier: "Request Identifier",
  groupIdentifier: "Group Identifier",
  initiatedBy: "Initiated By",
  initiatorIdentifier: "Initiator Identifier",
  activity: "Activity",
  timeSensitive: "Time Sensitive",
  imageURL: "Image URL",
  // True on a request the sender made from scratch. See `FirestoreKeys.BoredRequest.custom`.
  custom: "Custom",
  // Everyone the request was addressed to, the initiator included. Frozen at
  // send time: someone added to the group afterwards wasn't invited to this
  // one, and shouldn't have it appear after the fact.
  recipients: "Recipients",
  availabilitySuffix: " Availability",
  substatusSuffix: " Substatus",
  // See `FirestoreKeys.BoredRequest.quietEditField` in the app.
  quietEditSuffix: " Quiet Edit",
};

const USER_FIELDS = {
  fcmToken: "FCM Token",
  status: "Status",
  // True when `status` is the "busy" stand-in for a custom status.
  customStatus: "Custom Status",
  name: "Name",
  userIdentifier: "User Identifier",
  phoneNumber: "Phone Number",
  // The phone number in E.164 without the "+", e.g. "16308706109". Stored so
  // contact matching can be a query instead of a scan.
  phoneKey: "Phone Key",
  // Every value this account can be found by: `phoneKey`, plus the last ten
  // digits it used to be keyed by alone. Queried instead of `phoneKey` so one
  // filter finds an account whichever scheme its document was written with.
  phoneKeys: "Phone Keys",
  profileImageURL: "Profile Image URL",
  substatus: "Substatus",
  joined: "Joined",
  explicit: "Explicit",
  // The handle, without the "@". Written only by `setHandle`.
  handle: "Handle",
};

const GROUP_FIELDS = {
  people: "People",
  name: "Name",
  direct: "Direct",
};

const BLOCKED_FIELDS = {
  blockingUserIdentifier: "Blocking User's Identifier",
  blockedUserIdentifier: "Blocked User's Identifier",
};

/**
 * Titles for a response push, keyed by the availability that was chosen.
 * Must stay in step with `BoredResponseCategory` in the app — "custom" is a
 * reply that deliberately didn't say whether the person is free.
 */
const RESPONSE_TITLES = {
  "available": (name) => `${name} is in!`,
  "busy": (name) => `${name} might be busy`,
  "not available": (name) => `${name} is not available`,
  "custom": (name) => `${name} replied`,
  // Passed on an explicit-only request without opening it. Must match
  // `BoredResponseCategory.optedOut` in the app.
  "opted out": (name) => `${name} doesn't want any part of this`,
};

/**
 * Activities whose request only goes out in full to people with explicit mode
 * on. Must stay in step with `NotificationTitle.isExplicitOnly` in the app;
 * these are the raw values, which is what lands in the request's `Activity`.
 */
const EXPLICIT_ONLY_ACTIVITIES = new Set([
  "wants to get drunk",
  "wants to do drugs",
  "wants to get it on with you",
]);

/** What everyone else sees instead. Matches `NotificationTitle.censoredPhrase`. */
const CENSORED_ACTIVITY = "wants to do something naughty";

/** The response availability for passing on one of those. */
const OPTED_OUT = "opted out";

// MARK: - Shared recipient resolution

/**
 * Everyone who should receive a push about something `actorUID` did: the
 * request's recipients minus the actor, minus blocked pairs in either
 * direction, minus anyone on "do not disturb", minus empty or placeholder
 * tokens.
 *
 * `people` comes from the request's own `Recipients` array now rather than from
 * the group document, so the set pushed to is exactly the set the request was
 * addressed to. The group is still fetched, because the response push labels
 * itself with the group's name.
 *
 * Returns `{ tokens, tokenToUID, groupDoc }`.
 */
async function resolveRecipients(db, groupId, actorUID, people) {
  const groupDoc = await db.collection(COLLECTIONS.friendGroups).doc(groupId).get();

  if (!Array.isArray(people) || people.length === 0) {
    logger.info("Request has no recipients", { groupId });
    return { tokens: [], tokenToUID: new Map(), groupDoc };
  }

  const [outgoingBlockSnap, incomingBlockSnap] = await Promise.all([
    db
      .collection(COLLECTIONS.blockedUsers)
      .where(BLOCKED_FIELDS.blockingUserIdentifier, "==", actorUID)
      .get(),
    db
      .collection(COLLECTIONS.blockedUsers)
      .where(BLOCKED_FIELDS.blockedUserIdentifier, "==", actorUID)
      .get(),
  ]);

  const blockedByActor = new Set();
  for (const doc of outgoingBlockSnap.docs) {
    const uid = doc.get(BLOCKED_FIELDS.blockedUserIdentifier);
    if (uid) blockedByActor.add(uid);
  }
  const blockingActor = new Set();
  for (const doc of incomingBlockSnap.docs) {
    const uid = doc.get(BLOCKED_FIELDS.blockingUserIdentifier);
    if (uid) blockingActor.add(uid);
  }

  const candidateUIDs = people.filter(
    (uid) =>
      typeof uid === "string" &&
      uid !== actorUID &&
      !blockedByActor.has(uid) &&
      !blockingActor.has(uid),
  );

  if (candidateUIDs.length === 0) {
    logger.info("No candidates remain after filtering", { groupId, actorUID });
    return { tokens: [], tokenToUID: new Map(), groupDoc };
  }

  const [actorDoc, ...userDocs] = await Promise.all([
    db.collection(COLLECTIONS.users).doc(actorUID).get(),
    ...candidateUIDs.map((uid) => db.collection(COLLECTIONS.users).doc(uid).get()),
  ]);

  // Filtering by UID isn't enough on its own: a device that has been signed in
  // to more than one account can leave its token on an old account's document,
  // and pushing that token delivers the message back to the person who caused
  // it. Excluding the actor's own token covers that directly.
  const actorToken = actorDoc.exists ? actorDoc.get(USER_FIELDS.fcmToken) : null;

  const tokens = [];
  const tokenToUID = new Map();
  // Tokens whose owner has explicit mode on — the only ones a response push
  // may carry explicit words to.
  const explicitTokens = new Set();
  for (let i = 0; i < userDocs.length; i++) {
    const userDoc = userDocs[i];
    if (!userDoc.exists) continue;
    if (userDoc.get(USER_FIELDS.status) === "do not disturb") continue;

    const token = userDoc.get(USER_FIELDS.fcmToken);
    if (typeof token !== "string" || token.length === 0 || token === "no token") continue;
    if (actorToken && token === actorToken) {
      logger.info("Skipped a token that matches the actor's", { uid: candidateUIDs[i] });
      continue;
    }
    tokens.push(token);
    tokenToUID.set(token, candidateUIDs[i]);
    if (userDoc.get(USER_FIELDS.explicit) === true) explicitTokens.add(token);
  }

  return { tokens, tokenToUID, explicitTokens, groupDoc };
}

/** Clears FCM tokens that the service reports as dead. */
async function clearStaleTokens(db, response, tokens, tokenToUID) {
  if (response.failureCount === 0) return;

  const staleTokens = [];
  response.responses.forEach((r, idx) => {
    if (!r.success && r.error) {
      const code = r.error.code;
      if (
        code === "messaging/registration-token-not-registered" ||
        code === "messaging/invalid-registration-token" ||
        code === "messaging/invalid-argument"
      ) {
        staleTokens.push(tokens[idx]);
      } else {
        logger.warn("Push failed for a token", { code, message: r.error.message });
      }
    }
  });

  await Promise.all(
    staleTokens.map(async (token) => {
      const uid = tokenToUID.get(token);
      if (!uid) return;
      try {
        const userRef = db.collection(COLLECTIONS.users).doc(uid);
        const current = (await userRef.get()).get(USER_FIELDS.fcmToken);
        if (current === token) {
          await userRef.update({ [USER_FIELDS.fcmToken]: "" });
          logger.info("Cleared stale FCM token", { uid });
        }
      } catch (err) {
        logger.warn("Failed to clear stale token", { uid, err: err.message });
      }
    }),
  );
}

/**
 * Who sent the request.
 *
 * `Initiator Identifier` is written on every request the current app creates.
 * The fallback reads it back off the only `<uid> Availability` key present at
 * create time, which is how this worked before the field existed — kept so a
 * request written by an older build still fans out.
 */
function initiatorUIDFrom(data) {
  const stored = data[REQUEST_FIELDS.initiatorIdentifier];
  if (typeof stored === "string" && stored.length > 0) return stored;

  for (const key of Object.keys(data)) {
    if (key.endsWith(REQUEST_FIELDS.availabilitySuffix)) {
      return key.slice(0, -REQUEST_FIELDS.availabilitySuffix.length);
    }
  }
  return null;
}

// MARK: - New bored request

exports.fanOutBoredRequest = onDocumentCreated(
  { document: REQUEST_DOCUMENT, region: REGION },
  async (event) => {
    const snap = event.data;
    if (!snap) {
      logger.warn("No snapshot in event");
      return;
    }

    const data = snap.data();
    const requestId = event.params.requestId;
    // The group is a field on the request now that requests aren't nested
    // inside one.
    const groupId = data[REQUEST_FIELDS.groupIdentifier];
    if (!groupId) {
      logger.warn("Request has no group identifier", { requestId });
      return;
    }

    const activity = data[REQUEST_FIELDS.activity];
    const initiatorName = data[REQUEST_FIELDS.initiatedBy];
    const timeSensitive = data[REQUEST_FIELDS.timeSensitive] === true;
    const rawImageURL = data[REQUEST_FIELDS.imageURL];
    // Only forward a usable https URL — the notification service extension
    // downloads whatever lands in `url`, so junk here costs delivery latency.
    const imageURL =
      typeof rawImageURL === "string" && rawImageURL.startsWith("https://")
        ? rawImageURL
        : null;

    if (!activity || !initiatorName) {
      logger.warn("Missing activity or initiator name", { requestId, groupId });
      return;
    }

    const initiatorUID = initiatorUIDFrom(data);
    if (!initiatorUID) {
      logger.warn("Could not determine initiator UID from request", { requestId, groupId });
      return;
    }

    const db = getFirestore();
    const { tokens, tokenToUID, explicitTokens } = await resolveRecipients(
      db,
      groupId,
      initiatorUID,
      data[REQUEST_FIELDS.recipients],
    );

    if (tokens.length === 0) {
      logger.info("No deliverable tokens", { requestId, groupId });
      return;
    }

    // An explicit-only activity goes out in full only to people with explicit
    // mode on. Everyone else is told it's "something naughty", without the
    // artwork or the one-tap reply buttons: the app keeps it blurred until
    // they turn explicit mode on or pass on it.
    // A homemade request is explicit-only whatever it says: nobody vets its
    // words or its picture. Matches `BoredRequest.isExplicitOnly` in the app.
    const isCustom = data[REQUEST_FIELDS.custom] === true;
    const isExplicitOnly = isCustom || EXPLICIT_ONLY_ACTIVITIES.has(activity);
    const audiences = isExplicitOnly
      ? [
          { tokens: tokens.filter((t) => explicitTokens.has(t)), censored: false },
          { tokens: tokens.filter((t) => !explicitTokens.has(t)), censored: true },
        ]
      : [{ tokens, censored: false }];

    for (const audience of audiences) {
      if (audience.tokens.length === 0) continue;
      const { censored } = audience;
      const shownActivity = censored ? CENSORED_ACTIVITY : activity;
      const shownImageURL = censored ? null : imageURL;

      const message = {
        tokens: audience.tokens,
        notification: {
          title: `${initiatorName} ${shownActivity}`,
          body: censored ? "explicit mode only. tap to see your options." : "tap to respond",
        },
        data: {
          requestId,
          groupId,
          activity: shownActivity,
          initiator: initiatorName,
          initiatorUID,
          timeSensitive: timeSensitive ? "true" : "false",
          // `NotificationService` reads this key out of `userInfo` and attaches
          // the download as a UNNotificationAttachment, which is what puts the
          // artwork on the banner and in the expanded notification.
          ...(shownImageURL ? { url: shownImageURL } : {}),
        },
        apns: {
          headers: {
            "apns-priority": timeSensitive ? "10" : "5",
            "apns-push-type": "alert",
          },
          payload: {
            aps: {
              sound: "default",
              "thread-id": groupId,
              // No category on the censored copy: its reply buttons would let
              // someone answer a request they haven't been allowed to see.
              ...(censored ? {} : { category: "CustomPush" }),
              "mutable-content": 1,
              "interruption-level": timeSensitive ? "time-sensitive" : "active",
            },
          },
        },
        android: {
          priority: timeSensitive ? "high" : "normal",
          notification: {
            channelId: timeSensitive ? "wtm_time_sensitive" : "wtm_default",
            ...(shownImageURL ? { imageUrl: shownImageURL } : {}),
          },
        },
      };

      const response = await getMessaging().sendEachForMulticast(message);

      logger.info("Request fan-out complete", {
        requestId,
        groupId,
        timeSensitive,
        censored,
        hasImage: shownImageURL !== null,
        delivered: response.successCount,
        failed: response.failureCount,
        totalRecipients: audience.tokens.length,
      });

      await clearStaleTokens(db, response, audience.tokens, tokenToUID);
    }
  },
);

// MARK: - Response to a bored request

/**
 * Finds who just answered by diffing the per-person response fields.
 *
 * The client writes `<uid> Availability` and `<uid> Substatus` together, so one
 * changed key is enough to identify the responder. A repeat of the same send
 * rewrites the document with identical values and so changes nothing here,
 * which is what keeps it from pushing a second time.
 */
function changedResponderUID(before, after) {
  const keys = new Set([...Object.keys(before), ...Object.keys(after)]);

  for (const key of keys) {
    let uid = null;
    if (key.endsWith(REQUEST_FIELDS.availabilitySuffix)) {
      uid = key.slice(0, -REQUEST_FIELDS.availabilitySuffix.length);
    } else if (key.endsWith(REQUEST_FIELDS.substatusSuffix)) {
      uid = key.slice(0, -REQUEST_FIELDS.substatusSuffix.length);
    }
    if (!uid) continue;

    if (before[key] !== after[key]) return uid;
  }
  return null;
}

exports.fanOutBoredResponse = onDocumentUpdated(
  { document: REQUEST_DOCUMENT, region: REGION },
  async (event) => {
    const before = event.data && event.data.before ? event.data.before.data() : null;
    const after = event.data && event.data.after ? event.data.after.data() : null;
    if (!before || !after) {
      logger.warn("Missing before/after in update event");
      return;
    }

    const requestId = event.params.requestId;
    const groupId = after[REQUEST_FIELDS.groupIdentifier];
    if (!groupId) {
      logger.warn("Request has no group identifier", { requestId });
      return;
    }

    const responderUID = changedResponderUID(before, after);
    if (!responderUID) {
      // An edit that touched something other than a response — nothing to say.
      return;
    }

    // The app censoring an answer already given after its author turned
    // explicit mode off. Not a new answer, so nobody needs telling.
    if (after[`${responderUID}${REQUEST_FIELDS.quietEditSuffix}`] === true) {
      logger.info("Quiet edit to a response, not relaying", { requestId, groupId, responderUID });
      return;
    }

    const availability = after[`${responderUID}${REQUEST_FIELDS.availabilitySuffix}`];
    const substatus = after[`${responderUID}${REQUEST_FIELDS.substatusSuffix}`];
    if (typeof substatus !== "string" || substatus.length === 0) {
      logger.info("Response has no message to relay", { requestId, groupId, responderUID });
      return;
    }

    const db = getFirestore();

    const responderDoc = await db.collection(COLLECTIONS.users).doc(responderUID).get();
    const responderName = responderDoc.exists ? responderDoc.get(USER_FIELDS.name) : null;
    if (!responderName) {
      logger.warn("Could not resolve the responder's name", { requestId, responderUID });
      return;
    }

    const resolved = await resolveRecipients(
      db,
      groupId,
      responderUID,
      after[REQUEST_FIELDS.recipients],
    );
    const { tokenToUID, explicitTokens, groupDoc } = resolved;
    // Passing on an explicit-only request sends a comeback aimed at whoever
    // sent it, so it goes to them alone rather than the whole group.
    const senderUID = availability === OPTED_OUT ? initiatorUIDFrom(after) : null;
    const tokens = senderUID
      ? resolved.tokens.filter((t) => tokenToUID.get(t) === senderUID)
      : resolved.tokens;

    if (tokens.length === 0) {
      logger.info("No deliverable tokens for response", { requestId, groupId });
      return;
    }

    const titleFor = RESPONSE_TITLES[availability] || RESPONSE_TITLES["custom"];
    const title = titleFor(responderName);
    // Explicit words only go to people who've opted into them. Everyone else
    // is told there's something to see, and sees it behind the app's
    // tap-to-reveal — so their copy leaves the words out of `data` too.
    const isExplicit = isExplicitText(substatus);
    const audiences = isExplicit
      ? [
          { tokens: tokens.filter((t) => explicitTokens.has(t)), body: `they said "${substatus}"`, substatus },
          { tokens: tokens.filter((t) => !explicitTokens.has(t)), body: "they said something naughty. open the app to see it.", substatus: "" },
        ]
      : [{ tokens, body: `they said "${substatus}"`, substatus }];

    // A direct group's name isn't anything a person chose, so it's only worth
    // showing for real groups — same rule the request screens follow.
    const isDirect = groupDoc.get(GROUP_FIELDS.direct) === true;
    const groupName = groupDoc.get(GROUP_FIELDS.name);
    const subtitle = !isDirect && typeof groupName === "string" ? groupName : null;

    for (const audience of audiences) {
      if (audience.tokens.length === 0) continue;
      const { body } = audience;

      const message = {
        tokens: audience.tokens,
        notification: { title, body },
        data: {
          requestId,
          groupId,
          responderUID,
          responder: responderName,
          availability: typeof availability === "string" ? availability : "custom",
          substatus: audience.substatus,
        },
        apns: {
          headers: {
            // Never time-sensitive: an answer is worth knowing, not worth
            // breaking through a Focus for.
            "apns-priority": "5",
            "apns-push-type": "alert",
          },
          payload: {
            aps: {
              // Spelled out here rather than left to the common `notification`
              // block, because a subtitle has no equivalent there.
              alert: {
                title,
                ...(subtitle ? { subtitle } : {}),
                body,
              },
              sound: "default",
              // Same thread as the request, so an answer files itself under the
              // notification it's answering.
              "thread-id": groupId,
              "interruption-level": "active",
              // No `category`: a response carries no reply buttons of its own.
              // Tapping it still deep-links, off `requestId` / `groupId` above.
            },
          },
        },
        android: {
          priority: "normal",
          notification: { channelId: "wtm_default" },
        },
      };

      const response = await getMessaging().sendEachForMulticast(message);

      logger.info("Response fan-out complete", {
        requestId,
        groupId,
        responderUID,
        availability,
        delivered: response.successCount,
        failed: response.failureCount,
        explicit: isExplicit,
        totalRecipients: audience.tokens.length,
      });
      await clearStaleTokens(db, response, audience.tokens, tokenToUID);
    }
  },
);

// MARK: - Contact matching

/**
 * The values to look for, given one entry from a caller.
 *
 * The app sends keys it has already worked out with PhoneNumberKit — it knows
 * which country a contact saved as "(630) 870-6109" belongs to and this
 * function doesn't — so the digits are taken as they arrive. The last ten are
 * added as a second candidate for two reasons: a document that
 * `scripts/migrate.js` hasn't reached is still keyed that way, and a build of
 * the app from before the rework sends the number rather than a key.
 *
 * Deliberately no parsing here. Guessing a country from us-central1 is how
 * "+44 7911 123456" and a US number ending 911-123456 would become the same
 * person.
 */
function candidateKeys(raw) {
  if (typeof raw !== "string") return [];

  const digits = raw.replace(/\D/g, "");
  // Short enough to be an extension or a shortcode rather than a subscriber.
  if (digits.length < 7) return [];

  const legacy = digits.slice(-10);
  return legacy === digits ? [digits] : [digits, legacy];
}

/** The subset of a user document that's safe to hand another account. */
function publicProfile(doc) {
  return {
    // Named to match `User`'s CodingKeys so the app decodes the result
    // directly rather than needing a parallel type.
    "Name": doc.get(USER_FIELDS.name) || "",
    "Phone Number": doc.get(USER_FIELDS.phoneNumber) || "",
    "User Identifier": doc.get(USER_FIELDS.userIdentifier) || doc.id,
    // Deliberately blank. The token is this account's push credential and no
    // business of whoever is searching; the app only needs its own, which it
    // keeps in the Keychain.
    "FCM Token": "",
    "Status": doc.get(USER_FIELDS.status) || "",
    // Older builds ignore this and show the "busy" stand-in in `Status`.
    "Custom Status": doc.get(USER_FIELDS.customStatus) === true,
    "Substatus": doc.get(USER_FIELDS.substatus) || "",
    "Profile Image URL": doc.get(USER_FIELDS.profileImageURL) || "",
    "Joined": doc.get(USER_FIELDS.joined) || "",
    "Explicit": doc.get(USER_FIELDS.explicit) === true,
    "Handle": doc.get(USER_FIELDS.handle) || "",
  };
}

/**
 * Matches phone numbers against accounts and returns only the ones that hit.
 *
 * This backs both the contact importer, which sends every number in the
 * address book, and the add-friend screen, which sends one. Previously the
 * first of those read the entire `users` collection to the device and matched
 * locally — billed per account in the database, per import — and the second ran
 * a client-side query over the same collection. The security rules now deny
 * `list` on `users`, so this is the only way in.
 *
 * Takes `{ phoneNumbers: string[] }` — match keys from a current app, raw
 * numbers from an older one — and returns `{ matches: [{ phoneKey, profile }] }`,
 * keyed so the caller can pair a result back to the contact it came from.
 */
exports.findUsersByPhone = onCall({ region: REGION }, async (request) => {
  if (!request.auth) {
    throw new HttpsError("unauthenticated", "Sign in first.");
  }

  const raw = request.data && request.data.phoneNumbers;
  if (!Array.isArray(raw)) {
    throw new HttpsError("invalid-argument", "phoneNumbers must be an array.");
  }

  // A full address book is a legitimate request, but it shouldn't be unbounded:
  // each batch of 30 is a query, so this caps one call's cost. The app splits
  // a large address book across calls rather than hitting this.
  const MAX_NUMBERS = 3000;
  if (raw.length > MAX_NUMBERS) {
    throw new HttpsError("invalid-argument", `At most ${MAX_NUMBERS} numbers per call.`);
  }

  const keys = [...new Set(raw.flatMap(candidateKeys))];
  if (keys.length === 0) {
    return { matches: [] };
  }

  const db = getFirestore();
  const chunks = [];
  for (let i = 0; i < keys.length; i += IN_FILTER_LIMIT) {
    chunks.push(keys.slice(i, i + IN_FILTER_LIMIT));
  }

  // Two filters per chunk, because either side of this may be mid-migration
  // and each covers what the other can't:
  //
  //   `Phone Keys` catches an account whose document has been rewritten but
  //   whose caller hasn't been — an old build sends "6308706109" and the
  //   document is now keyed "16308706109", but it still lists both.
  //
  //   `Phone Key` catches the reverse: a document `scripts/migrate.js` hasn't
  //   reached has no `Phone Keys` at all, and is found only because the app
  //   sends the last ten digits alongside the real key.
  //
  // The second one can go once every document has the array.
  const users = db.collection(COLLECTIONS.users);
  const snapshots = await Promise.all(
    chunks.flatMap((chunk) => [
      users.where(USER_FIELDS.phoneKeys, "array-contains-any", chunk).get(),
      users.where(USER_FIELDS.phoneKey, "in", chunk).get(),
    ]),
  );

  const matches = [];
  const seen = new Set();
  for (const snapshot of snapshots) {
    for (const doc of snapshot.docs) {
      // Answered with the account's canonical key, not whichever candidate
      // found it, so the app can tell an exact match from one that only met
      // on the last ten digits.
      const key = doc.get(USER_FIELDS.phoneKey);
      if (typeof key !== "string" || key === "" || seen.has(key)) continue;
      // A soft-deleted account is a tombstone, not someone to offer as a
      // friend.
      if (doc.get(USER_FIELDS.name) === "user deleted") continue;
      seen.add(key);
      matches.push({ phoneKey: key, profile: publicProfile(doc) });
    }
  }

  logger.info("Phone match complete", {
    requested: keys.length,
    queries: snapshots.length,
    matched: matches.length,
  });

  return { matches };
});

// MARK: - Handles

/**
 * Claims a handle for the caller, releasing any they held before.
 *
 * Takes `{ handle: string | null }`; null (or "") drops the current one, which
 * account deletion uses to free it up. Returns `{ handle }`, what the account
 * holds afterwards.
 *
 * Refusals carry `details.reason`, which the app maps to a message:
 * `invalid-argument` for a handle that breaks a rule (see handles.js), and
 * `already-exists` when someone else holds it.
 *
 * Uniqueness comes from `handles/{handle}`: the claim reads that document and
 * writes it in the same transaction as the profile, so two people racing for
 * one handle can't both get it.
 */
exports.setHandle = onCall({ region: REGION }, async (request) => {
  if (!request.auth) {
    throw new HttpsError("unauthenticated", "Sign in first.");
  }
  const uid = request.auth.uid;

  const raw = request.data ? request.data.handle : null;
  if (raw !== null && raw !== undefined && typeof raw !== "string") {
    throw new HttpsError("invalid-argument", "handle must be a string or null.", { reason: "badCharacters" });
  }
  const handle = raw ? normalizeHandle(raw) : null;
  if (handle) {
    const problem = handleProblem(handle);
    if (problem) {
      throw new HttpsError("invalid-argument", `Handle refused: ${problem}.`, { reason: problem });
    }
  }

  const db = getFirestore();
  const userRef = db.collection(COLLECTIONS.users).doc(uid);
  const handles = db.collection(COLLECTIONS.handles);

  await db.runTransaction(async (tx) => {
    // Every read before any write, as transactions require.
    const user = await tx.get(userRef);
    if (!user.exists) {
      throw new HttpsError("failed-precondition", "No profile for this account.");
    }
    if (handle && user.get(USER_FIELDS.name) === "user deleted") {
      throw new HttpsError("failed-precondition", "This account has been deleted.");
    }

    const current = user.get(USER_FIELDS.handle) || null;
    if (current === handle) return;

    const newRef = handle ? handles.doc(handle) : null;
    const oldRef = current ? handles.doc(current) : null;
    const [claimed, previous] = await Promise.all([
      newRef ? tx.get(newRef) : null,
      oldRef ? tx.get(oldRef) : null,
    ]);

    if (claimed && claimed.exists && claimed.get("User Identifier") !== uid) {
      throw new HttpsError("already-exists", "Handle taken.", { reason: "taken" });
    }

    // Only release the old one if it's still ours.
    if (previous && previous.exists && previous.get("User Identifier") === uid) {
      tx.delete(oldRef);
    }
    if (newRef) {
      tx.set(newRef, { "User Identifier": uid, "Claimed": FieldValue.serverTimestamp() });
    }
    tx.update(userRef, { [USER_FIELDS.handle]: handle || FieldValue.delete() });
  });

  logger.info("Handle updated", { uid, claimed: handle !== null });
  return { handle };
});

// MARK: - Added to a group

/**
 * Tells people they've been added to a group.
 *
 * The app adds members with an `arrayUnion` on `People`, and a new group is
 * created holding only its owner before anyone else is added, so diffing
 * `People` on update catches both "made a group with you" and "added you to
 * an existing one". The auth context says who made the write, which the rules
 * already require to be a member, so that's who gets named in the push.
 *
 * Direct groups are skipped: they back 1:1 requests and aren't anything a
 * person would recognise as being "added to".
 */
exports.notifyAddedToGroup = onDocumentUpdatedWithAuthContext(
  { document: `${COLLECTIONS.friendGroups}/{groupId}`, region: REGION },
  async (event) => {
    const before = event.data && event.data.before ? event.data.before.data() : null;
    const after = event.data && event.data.after ? event.data.after.data() : null;
    if (!before || !after) return;
    if (after[GROUP_FIELDS.direct] === true) return;

    const groupId = event.params.groupId;
    const beforePeople = new Set(
      Array.isArray(before[GROUP_FIELDS.people]) ? before[GROUP_FIELDS.people] : [],
    );
    const afterPeople = Array.isArray(after[GROUP_FIELDS.people]) ? after[GROUP_FIELDS.people] : [];
    const added = afterPeople.filter((uid) => typeof uid === "string" && !beforePeople.has(uid));
    if (added.length === 0) return;

    // Only app users can write groups under the rules, so anything else is an
    // admin or console edit, and there's nobody to credit or block-check.
    const adderUID = event.authType === "app_user" ? event.authId : null;
    if (!adderUID) {
      logger.info("Group members added without a user auth context", { groupId, authType: event.authType });
      return;
    }

    const db = getFirestore();
    const adderDoc = await db.collection(COLLECTIONS.users).doc(adderUID).get();
    const adderName = adderDoc.exists ? adderDoc.get(USER_FIELDS.name) : null;
    if (!adderName) {
      logger.warn("Could not resolve the adder's name", { groupId, adderUID });
      return;
    }

    // Same filtering as the request pushes: drops the adder, blocked pairs,
    // "do not disturb" and dead tokens.
    const { tokens, tokenToUID } = await resolveRecipients(db, groupId, adderUID, added);
    if (tokens.length === 0) {
      logger.info("No deliverable tokens for group add", { groupId });
      return;
    }

    const groupName = after[GROUP_FIELDS.name];
    const title =
      typeof groupName === "string" && groupName.length > 0
        ? `${adderName} added you to ${groupName}`
        : `${adderName} added you to a group`;
    const body = "see who else is in";

    const message = {
      tokens,
      notification: { title, body },
      data: { type: "groupAdded", groupId, adderUID, adder: adderName },
      apns: {
        headers: { "apns-priority": "5", "apns-push-type": "alert" },
        payload: {
          aps: {
            sound: "default",
            "thread-id": groupId,
            "interruption-level": "active",
          },
        },
      },
      android: {
        priority: "normal",
        notification: { channelId: "wtm_default" },
      },
    };

    const response = await getMessaging().sendEachForMulticast(message);

    logger.info("Group add push complete", {
      groupId,
      adderUID,
      added: added.length,
      delivered: response.successCount,
      failed: response.failureCount,
    });

    await clearStaleTokens(db, response, tokens, tokenToUID);
  },
);

// MARK: - Last person left a group

/**
 * Deletes a group once its last member leaves, along with every bored request
 * that was sent to it.
 *
 * Leaving is an `arrayRemove` on `People`, and the rules only let members read
 * or write a group, so a group with nobody in it is unreachable for good. The
 * rules also refuse deletes from the app, which is why this happens here, where
 * the Admin SDK bypasses them.
 *
 * Requests carry their own frozen `Recipients`, so someone who left could
 * still see an open one in their requests tab. Those are deleted too, expired
 * ones included: the TTL policy would get to them eventually, but there's no
 * reason to keep them around for a group that no longer exists.
 *
 * Only fires on the transition from non-empty to empty, so an admin edit to an
 * already-empty group doesn't run it again.
 */
exports.deleteEmptyGroup = onDocumentUpdated(
  { document: `${COLLECTIONS.friendGroups}/{groupId}`, region: REGION },
  async (event) => {
    const before = event.data && event.data.before ? event.data.before.data() : null;
    const after = event.data && event.data.after ? event.data.after.data() : null;
    if (!before || !after) return;

    const beforePeople = Array.isArray(before[GROUP_FIELDS.people]) ? before[GROUP_FIELDS.people] : [];
    const afterPeople = Array.isArray(after[GROUP_FIELDS.people]) ? after[GROUP_FIELDS.people] : [];
    if (beforePeople.length === 0 || afterPeople.length > 0) return;

    const groupId = event.params.groupId;
    const db = getFirestore();

    const requests = await db
      .collection(COLLECTIONS.boredRequests)
      .where(REQUEST_FIELDS.groupIdentifier, "==", groupId)
      .get();

    // Requests go first: if this dies partway through, the group is still
    // there to show the cleanup didn't finish, rather than requests pointing
    // at a group that's already gone.
    const writer = db.bulkWriter();
    for (const doc of requests.docs) {
      writer.delete(doc.ref);
    }
    await writer.close();

    await db.collection(COLLECTIONS.friendGroups).doc(groupId).delete();

    logger.info("Deleted empty group", { groupId, requestsDeleted: requests.size });
  },
);

// MARK: - Storage cleanup

/** Storage folders the app writes to. Must match `StorageManager` in the app. */
const STORAGE_PATHS = {
  profileImage: (uid) => `profile images/${uid} - profile image.png`,
  requestImagesFolder: (uid) => `request images/${uid}/`,
  requestImagesRoot: "request images/",
};

/**
 * The object path inside a Firebase Storage download URL, e.g.
 * `request images/<uid>/<send id>.jpg`, or null for anything else.
 */
function storagePathFromURL(url) {
  if (typeof url !== "string") return null;
  try {
    const match = new URL(url).pathname.match(/\/o\/(.+)$/);
    return match ? decodeURIComponent(match[1]) : null;
  } catch {
    return null;
  }
}

/**
 * Deletes a custom request's photo once the last request using it is gone.
 *
 * Requests are removed by the TTL policy on `Expires At` (and by
 * `deleteEmptyGroup`), which deletes server side, so there's no client around
 * to clean up after them. One send writes a request per group but uploads the
 * photo once, and the sender can extend one of those requests without the
 * others, so the photo stays until no request points at it. Whichever request
 * goes last sees none left and deletes it.
 */
exports.deleteRequestImage = onDocumentDeleted(
  { document: REQUEST_DOCUMENT, region: REGION },
  async (event) => {
    const data = event.data ? event.data.data() : null;
    if (!data || data[REQUEST_FIELDS.custom] !== true) return;

    const url = data[REQUEST_FIELDS.imageURL];
    const path = storagePathFromURL(url);
    // Only ever the custom request folder: a request that borrowed one of the
    // built-in pictures points at the shared activity art, which stays.
    if (!path || !path.startsWith(STORAGE_PATHS.requestImagesRoot)) return;

    const stillUsed = await getFirestore()
      .collection(COLLECTIONS.boredRequests)
      .where(REQUEST_FIELDS.imageURL, "==", url)
      .limit(1)
      .get();
    if (!stillUsed.empty) return;

    await getStorage().bucket().file(path).delete({ ignoreNotFound: true });
    logger.info("Deleted custom request image", { requestId: event.params.requestId, path });
  },
);

/**
 * Removes everything a deleted account left in Storage: its profile picture
 * and every custom request photo it uploaded. Runs once the Auth user is
 * gone, which is the last step of deleting an account in the app.
 */
exports.deleteUserFiles = functionsV1
  .region(REGION)
  .auth.user()
  .onDelete(async (user) => {
    const bucket = getStorage().bucket();
    await Promise.all([
      bucket.file(STORAGE_PATHS.profileImage(user.uid)).delete({ ignoreNotFound: true }),
      bucket.deleteFiles({ prefix: STORAGE_PATHS.requestImagesFolder(user.uid) }),
    ]);
    logger.info("Deleted a removed account's files", { uid: user.uid });
  });
