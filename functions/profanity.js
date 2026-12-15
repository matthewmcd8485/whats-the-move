/**
 * Server-side twin of the app's `ProfanityManager`, so a response push can be
 * toned down for recipients who have explicit mode off.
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

module.exports = { containsProfanity };
