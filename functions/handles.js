/**
 * The rules for a profile handle ("@joe-mama"). Mirrors `Handles.swift` in the
 * app, which checks the same things for instant feedback; this is the copy
 * that decides. Keep the two in step.
 */

const { handleContainsProfanity } = require("./profanity");

const MIN_LENGTH = 3;
const MAX_LENGTH = 20;

const RESERVED = new Set([
  "wtm", "whatsthemove", "admin", "administrator", "support", "help",
  "official", "staff", "moderator", "mod", "team", "root", "system",
  "deleted", "user-deleted", "userdeleted", "null", "undefined", "nil",
  "everyone", "anyone", "nobody", "you", "me", "security", "settings",
]);

/** Trimmed, without a leading "@", lowercased: the stored form. */
function normalizeHandle(raw) {
  return raw.trim().toLowerCase().replace(/^@+/, "");
}

/**
 * The first rule a normalized handle breaks, as the reason string the app
 * maps back to a message, or null if it's allowed.
 */
function handleProblem(handle) {
  if (!/^[a-z0-9._-]*$/.test(handle)) return "badCharacters";
  if (handle.length < MIN_LENGTH) return "tooShort";
  if (handle.length > MAX_LENGTH) return "tooLong";
  if (/^[._-]|[._-]$/.test(handle)) return "badEdges";
  if (/[._-]{2}/.test(handle)) return "doubledSeparators";
  if (!/[a-z]/.test(handle)) return "noLetters";
  if (RESERVED.has(handle) || RESERVED.has(handle.replace(/[._-]/g, ""))) return "reserved";
  if (handleContainsProfanity(handle)) return "explicit";
  return null;
}

module.exports = { normalizeHandle, handleProblem };
