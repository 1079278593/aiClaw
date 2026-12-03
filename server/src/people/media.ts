import { randomBytes } from "node:crypto";
import { mkdir, rm, writeFile } from "node:fs/promises";
import path from "node:path";
import sharp from "sharp";
import { normalizeImageBuffer } from "../media/image.js";
import { writeFileAtomic } from "../atomic.js";
import type { Person, PersonPhoto } from "./store.js";
import { PeopleError, readPerson, resolvePersonDir, savePerson } from "./store.js";

const MAX_PHOTOS = 30;
const AVATAR_NAME = "avatar.jpg";

function mediaDir(id: string, userDataDir?: string): string {
  return path.join(resolvePersonDir(id, userDataDir), "media");
}

export function personMediaRelPath(id: string, filename: string): string {
  return `people/${id}/media/${filename}`;
}

async function ensureMediaDir(id: string, userDataDir?: string): Promise<string> {
  await readPerson(id, userDataDir);
  const dir = mediaDir(id, userDataDir);
  await mkdir(dir, { recursive: true });
  return dir;
}

function newPhotoIdSync(): string {
  const stamp = new Date().toISOString().replace(/[-:]/g, "").replace(/\.\d{3}Z$/, "Z");
  const alphabet = "abcdefghijklmnopqrstuvwxyz0123456789";
  let suffix = "";
  for (const byte of randomBytes(2)) suffix += alphabet[byte % alphabet.length];
  return `${stamp}${suffix}`;
}

export async function setPersonAvatar(id: string, buffer: Buffer, userDataDir?: string): Promise<Person> {
  const normalized = await normalizeImageBuffer(buffer);
  const dir = await ensureMediaDir(id, userDataDir);
  const target = path.join(dir, AVATAR_NAME);
  const out =
    normalized.mimeType === "image/jpeg"
      ? normalized.buffer
      : await sharp(normalized.buffer).jpeg({ quality: 85, mozjpeg: true }).toBuffer();
  await writeFileAtomic(target, out);
  const person = await readPerson(id, userDataDir);
  const next = { ...person, avatar: AVATAR_NAME, updatedAt: new Date().toISOString() };
  await savePerson(next, userDataDir);
  return next;
}

export async function clearPersonAvatar(id: string, userDataDir?: string): Promise<Person> {
  const person = await readPerson(id, userDataDir);
  if (person.avatar) {
    await rm(path.join(mediaDir(id, userDataDir), person.avatar), { force: true }).catch(() => undefined);
  }
  const next: Person = { ...person, updatedAt: new Date().toISOString() };
  delete next.avatar;
  await savePerson(next, userDataDir);
  return next;
}

export async function addPersonPhoto(
  id: string,
  buffer: Buffer,
  note: string | undefined,
  userDataDir?: string,
): Promise<{ person: Person; photo: PersonPhoto }> {
  const person = await readPerson(id, userDataDir);
  const photos = [...(person.photos ?? [])];
  if (photos.length >= MAX_PHOTOS) throw new PeopleError(`相册最多 ${MAX_PHOTOS} 张`, 400);
  const normalized = await normalizeImageBuffer(buffer);
  const photoId = newPhotoIdSync();
  const ext = normalized.mimeType === "image/png" ? "png" : "jpg";
  const filename = `${photoId}.${ext}`;
  const dir = await ensureMediaDir(id, userDataDir);
  await writeFile(path.join(dir, filename), normalized.buffer);
  const trimmedNote = note?.trim();
  const photo: PersonPhoto = trimmedNote ? { id: photoId, file: filename, note: trimmedNote } : { id: photoId, file: filename };
  photos.unshift(photo);
  const next: Person = { ...person, photos, updatedAt: new Date().toISOString() };
  await savePerson(next, userDataDir);
  return { person: next, photo };
}

export async function patchPersonPhoto(
  id: string,
  photoId: string,
  patch: { note?: string },
  userDataDir?: string,
): Promise<Person> {
  const person = await readPerson(id, userDataDir);
  const photos = person.photos ?? [];
  const index = photos.findIndex((item: PersonPhoto) => item.id === photoId);
  if (index === -1) throw new PeopleError("照片不存在", 404);
  const nextNote = patch.note !== undefined ? patch.note.trim() : photos[index].note;
  const updated = { ...photos[index] };
  if (nextNote) updated.note = nextNote;
  else delete updated.note;
  const copy = [...photos];
  copy[index] = updated;
  const next: Person = { ...person, photos: copy, updatedAt: new Date().toISOString() };
  await savePerson(next, userDataDir);
  return next;
}

export async function deletePersonPhoto(id: string, photoId: string, userDataDir?: string): Promise<Person> {
  const person = await readPerson(id, userDataDir);
  const photos = person.photos ?? [];
  const item = photos.find((p: PersonPhoto) => p.id === photoId);
  if (!item) throw new PeopleError("照片不存在", 404);
  await rm(path.join(mediaDir(id, userDataDir), item.file), { force: true }).catch(() => undefined);
  const next: Person = {
    ...person,
    photos: photos.filter((p: PersonPhoto) => p.id !== photoId),
    updatedAt: new Date().toISOString(),
  };
  await savePerson(next, userDataDir);
  return next;
}