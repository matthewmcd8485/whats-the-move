/**
 * Server-side twin of the app's `ProfanityManager`, so a response push can be
 * toned down for recipients who have explicit mode off, and so a handle can be
 * refused no matter what the client claims to have checked.
 *
 * `blocked-words.txt` is a copy of the app's "Blocked Words List.txt", made by
 * the functions predeploy step in firebase.json — edit the app's list, not
 * this one. The matching rules mirror the Swift ones: case, accents and
 * surrounding punctuation are ignored, joined-up words ("fuck-off") are
 * checked piece by piece, and multi-word entries match as phrases.
 */

const fs = require("fs");
const path = require("path");

const JOINERS = /[-_/.,&+'"]/u;

/** Lowercased with accents and full-width forms folded away. */
function fold(text) {
  return text.normalize("NFKD").replace(/\p{M}/gu, "").toLowerCase();
}

/** Words only, single-spaced: what phrase matching compares. */
function phraseForm(text) {
  return text.split(/[^\p{L}\p{N}]+/u).filter(Boolean).join(" ");
}

const { words, phrases } = (() => {
  const words = new Set();
  const phrases = [];
  let list = "";
  try {
    list = fs.readFileSync(path.join(__dirname, "blocked-words.txt"), "utf8");
  } catch (error) {
    // Without the list nothing is flagged, so pushes go out as written —
    // loud in the logs rather than silently dropping every response.
    console.error("Couldn't load blocked-words.txt", error);
  }
  for (const entry of list.split(",")) {
    const folded = fold(entry).trim();
    if (!folded) continue;
    if (folded.includes(" ")) {
      const phrase = phraseForm(folded);
      if (phrase) phrases.push(phrase);
    } else {
      words.add(folded);
    }
  }
  return { words, phrases };
})();

function isBlockedToken(token) {
  const folded = fold(token);
  if (words.has(folded)) return true;
  const trimmed = folded.replace(/^\p{P}+|\p{P}+$/gu, "");
  if (words.has(trimmed)) return true;
  return trimmed.split(JOINERS).some((piece) => piece && words.has(piece));
}

/** Whether `text` contains anything on the blocked list. */
function containsProfanity(text) {
  if (typeof text !== "string" || text.length === 0) return false;
  if (text.split(/\s+/u).some((token) => token && isBlockedToken(token))) return true;
  const padded = ` ${phraseForm(fold(text))} `;
  return phrases.some((phrase) => padded.includes(` ${phrase} `));
}

/**
 * The explicit canned substatuses, lowercased. Must match
 * `Status.explicitSubstatuses` in the app. Most of them have no blocked word
 * in them, so the word list alone lets them through.
 */
const EXPLICIT_PRESETS = new Set([
  // available
  "down bad, taking applications", "bored enough to text my ex", "will third wheel for food",
  "dtf (down to function)", "free and making bad choices", "single and ready to fuck up",
  // busy
  "maybe, if you're paying", "only if my ex isn't coming", "might ghost. no promises.",
  "hungover and full of regret", "busy disappointing my parents", "faking having my shit together",
  // do not disturb
  "busy ignoring you specifically", "i'd rather eat glass", "dead inside, try never",
  "blocked you in my heart", "touch grass, not my phone", "go fuck yourself, respectfully",
]);

/**
 * Whether someone with explicit mode off shouldn't see `text`. Mirrors
 * `ExplicitMode.isExplicit` in the app: a blocked word, or one of the explicit
 * canned substatuses (matched the way `Status.isExplicitPreset` does).
 */
function isExplicit(text) {
  if (typeof text !== "string") return false;
  return EXPLICIT_PRESETS.has(text.trim().toLowerCase()) || containsProfanity(text);
}

/**
 * Whether a handle has anything on the blocked list in it, however it's
 * disguised. Mirrors `ProfanityManager.handleContainsProfanity` in the app:
 * the pieces between separators and digits, the whole thing with separators
 * removed, digits read as letters, blocked phrases run together, and a short
 * list of roots refused anywhere inside it.
 */
const HANDLE_ROOTS = [
  "fuck", "fuk", "fck", "shit", "cunt", "nigg", "faggot", "fagot",
  "whore", "slut", "porn", "pussy", "penis", "vagina", "bitch", "twat",
  "jizz", "dildo", "hitler", "retard",
];

const LEET = { "0": "o", "3": "e", "4": "a", "5": "s", "7": "t", "8": "b", "9": "g" };

/** `text` with look-alike digits read as letters; "1" both as "i" and "l". */
function leetReadings(text) {
  if (!/\p{N}/u.test(text)) return [];
  return ["i", "l"].map((one) =>
    [...text].map((c) => (c === "1" ? one : LEET[c] || c)).join(""),
  );
}

function handleContainsProfanity(handle) {
  if (typeof handle !== "string" || handle.length === 0) return false;
  const folded = fold(handle);
  const pieces = folded.split(/[^\p{L}\p{N}]+/u).filter(Boolean);
  const letterRuns = folded.split(/[^\p{L}]+/u).filter(Boolean);
  const collapsed = pieces.join("");

  const candidates = new Set([folded, collapsed, ...pieces, ...letterRuns]);
  for (const candidate of [...candidates]) {
    for (const reading of leetReadings(candidate)) candidates.add(reading);
  }
  for (const candidate of candidates) {
    if (words.has(candidate)) return true;
  }

  const padded = ` ${pieces.join(" ")} `;
  if (phrases.some((phrase) => padded.includes(` ${phrase} `))) return true;

  const squashed = phrases.map((phrase) => phrase.replace(/ /g, ""));
  return [collapsed, ...leetReadings(collapsed)].some((reading) =>
    HANDLE_ROOTS.some((root) => reading.includes(root)) ||
    squashed.some((phrase) => reading.includes(phrase)),
  );
}

module.exports = { containsProfanity, isExplicit, handleContainsProfanity };
