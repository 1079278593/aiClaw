import { readFile } from "node:fs/promises";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { getTestDir } from "../config/paths.js";
import { createPerson } from "./store.js";
import { addPersonPhoto, clearPersonAvatar, personMediaRelPath, setPersonAvatar } from "./media.js";
import { readPerson } from "./store.js";

function tinyPng(): Buffer {
  // 1x1 PNG
  return Buffer.from(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==",
    "base64",
  );
}

describe("people media", () => {
  it("设头像后 meta 与文件存在", async () => {
    const dir = getTestDir();
    const { person } = await createPerson("头像测", dir);
    const next = await setPersonAvatar(person.id, tinyPng(), dir);
    expect(next.avatar).toBe("avatar.jpg");
    const disk = await readFile(path.join(dir, "people", person.id, "media", "avatar.jpg"));
    expect(disk.length).toBeGreaterThan(0);
    const reloaded = await readPerson(person.id, dir);
    expect(reloaded.avatar).toBe("avatar.jpg");
    expect(personMediaRelPath(person.id, "avatar.jpg")).toBe(`people/${person.id}/media/avatar.jpg`);
    await clearPersonAvatar(person.id, dir);
    const cleared = await readPerson(person.id, dir);
    expect(cleared.avatar).toBeUndefined();
  });

  it("相册追加照片", async () => {
    const dir = getTestDir();
    const { person } = await createPerson("相册测", dir);
    const { person: withPhoto } = await addPersonPhoto(person.id, tinyPng(), "年会", dir);
    expect(withPhoto.photos?.length).toBe(1);
    expect(withPhoto.photos?.[0].note).toBe("年会");
  });
});