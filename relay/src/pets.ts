// Pets: the characters a user can pick on the watch. The catalog lives in
// pets/pets.json (the manifest format is documented in relay/README.md) and
// its art in pets/<id>/ (JPEG or PNG). The watch keeps only the chosen pet's
// pack, so the Series 3 never stores art it doesn't show.

import { readFile } from "node:fs/promises";
import { join, normalize, sep } from "node:path";

export const PET_STATES = ["idle", "listening", "thinking", "speaking", "error"] as const;
export type PetState = (typeof PET_STATES)[number];

export interface PetColors {
  /** Light top of the body gradient. */
  top: string;
  /** Darker bottom of the body gradient. */
  bottom: string;
  cheek: string;
  /** Eyes and mouth. */
  ink: string;
  glow: string;
}

export interface FrameSet {
  frameCount: number;
  fps: number;
  /** Paths relative to pets/<id>/, e.g. "idle/00.png". Empty = draw the blob. */
  frames: string[];
}

export interface PetManifest {
  id: string;
  defaultName: string;
  tagline: string;
  /** Goes into Claude's system prompt so each pet talks like itself. */
  personality: string;
  /** Relay voice id used when the user hasn't picked one. */
  voice: string;
  colors: PetColors;
  packVersion: number;
  states: Record<PetState, FrameSet>;
  /** Small front still for the picker (GET /pets/<id>/thumb). */
  thumb?: string;
  /** Views around the pet (front, then turning right) that the Digital Crown scrubs. */
  turntable?: { frameCount: number; frames: string[] };
}

export interface PetCatalog {
  formatVersion: number;
  pets: PetManifest[];
  /** Folder that holds pets.json and the art. */
  dir: string;
}

/** How a pet talks: the name the user gave it and its personality. */
export interface Persona {
  name: string;
  personality: string;
}

/** Largest pack served to the watch; art should be small, few-frame JPEGs or PNGs. */
export const MAX_PACK_BYTES = 1.5 * 1024 * 1024;

const HEX = /^#[0-9A-Fa-f]{6}$/;
const ID = /^[a-z0-9-]{1,32}$/;

/** Reads and checks pets/pets.json. Throws with a clear message if it's malformed. */
export async function loadPets(dir: string): Promise<PetCatalog> {
  const raw = JSON.parse(await readFile(join(dir, "pets.json"), "utf8")) as { formatVersion?: number; pets?: unknown };
  if (raw.formatVersion !== 1 || !Array.isArray(raw.pets)) throw new Error("pets.json: expected formatVersion 1 and a pets list");
  const seen = new Set<string>();
  for (const pet of raw.pets as PetManifest[]) {
    const where = `pets.json: pet "${pet?.id}"`;
    if (!pet || !ID.test(pet.id) || seen.has(pet.id)) throw new Error(`${where}: id must be unique, lowercase letters, digits or -`);
    seen.add(pet.id);
    if (!pet.defaultName || !pet.personality || !pet.voice) throw new Error(`${where}: defaultName, personality and voice are required`);
    for (const key of ["top", "bottom", "cheek", "ink", "glow"] as const) {
      if (!HEX.test(pet.colors?.[key] ?? "")) throw new Error(`${where}: colors.${key} must be #RRGGBB`);
    }
    for (const state of PET_STATES) {
      const set = pet.states?.[state];
      if (!set || !Array.isArray(set.frames) || set.frameCount !== set.frames.length || !(set.fps > 0 && set.fps <= 30)) {
        throw new Error(`${where}: states.${state} needs frames[], frameCount = frames.length and fps 1-30`);
      }
      for (const frame of set.frames) safeArtPath(dir, pet.id, frame);
    }
    if (pet.turntable !== undefined) {
      const t = pet.turntable;
      if (!Array.isArray(t?.frames) || t.frameCount !== t.frames.length) {
        throw new Error(`${where}: turntable needs frames[] and frameCount = frames.length`);
      }
      for (const frame of t.frames) safeArtPath(dir, pet.id, frame);
    }
    if (pet.thumb !== undefined) safeArtPath(dir, pet.id, pet.thumb);
  }
  return { formatVersion: 1, pets: raw.pets as PetManifest[], dir };
}

/** Resolves an art path inside pets/<id>/, refusing anything that escapes it. */
export function safeArtPath(dir: string, id: string, frame: string): string {
  const base = join(dir, id) + sep;
  const full = normalize(join(base, frame));
  if (!full.startsWith(base) || !/\.(png|jpg|jpeg)$/i.test(frame)) throw new Error(`pets.json: bad frame path "${frame}" for ${id}`);
  return full;
}

export function findPet(catalog: PetCatalog | undefined, id: unknown): PetManifest | undefined {
  return typeof id === "string" ? catalog?.pets.find((p) => p.id === id) : undefined;
}

/** What GET /pets shows for each pet: enough for the picker, no art. */
export function petSummary(pet: PetManifest) {
  const hasArt = PET_STATES.some((s) => pet.states[s].frameCount > 0) || (pet.turntable?.frameCount ?? 0) > 0;
  return {
    id: pet.id,
    defaultName: pet.defaultName,
    tagline: pet.tagline,
    voice: pet.voice,
    colors: pet.colors,
    packVersion: pet.packVersion,
    hasArt,
    hasThumb: pet.thumb !== undefined,
  };
}

/**
 * GET /pets/<id>/pack: the pet's manifest plus its frames inlined as base64,
 * keyed by their manifest path (a frame used by several states, or by the
 * turntable, is sent once). A pet without art gets a pack of a few hundred bytes.
 */
export async function buildPack(catalog: PetCatalog, pet: PetManifest) {
  const frames: Record<string, string> = {};
  let total = 0;
  const paths = [...PET_STATES.flatMap((s) => pet.states[s].frames), ...(pet.turntable?.frames ?? [])];
  for (const frame of paths) {
    if (Object.hasOwn(frames, frame)) continue;
    const bytes = await readFile(safeArtPath(catalog.dir, pet.id, frame));
    total += bytes.length;
    if (total > MAX_PACK_BYTES) throw new Error(`pack for ${pet.id} is over ${MAX_PACK_BYTES} bytes`);
    frames[frame] = bytes.toString("base64");
  }
  const { personality: _personality, ...manifest } = pet; // the prompt text stays on the relay
  return { formatVersion: catalog.formatVersion, pet: manifest, frames };
}

/** GET /pets/<id>/thumb: the picker still as raw image bytes, or undefined if the pet has none. */
export async function readThumb(catalog: PetCatalog, pet: PetManifest): Promise<{ bytes: Buffer; type: string } | undefined> {
  if (!pet.thumb) return undefined;
  const bytes = await readFile(safeArtPath(catalog.dir, pet.id, pet.thumb));
  return { bytes, type: /\.png$/i.test(pet.thumb) ? "image/png" : "image/jpeg" };
}

/** The name the user gave their pet, made safe to put in a prompt. */
export function cleanPetName(name: unknown, fallback: string): string {
  if (typeof name !== "string") return fallback;
  const cleaned = name
    .normalize("NFC")
    .replace(/[^\p{L}\p{N} '\-]/gu, "")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, 20);
  return cleaned || fallback;
}

/** The persona for a request: the catalog's personality and the user's name for it. */
export function personaFor(catalog: PetCatalog | undefined, petId: unknown, name: unknown): Persona | undefined {
  const pet = findPet(catalog, petId);
  if (!pet) return undefined;
  return { name: cleanPetName(name, pet.defaultName), personality: pet.personality };
}
