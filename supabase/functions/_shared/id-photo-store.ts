// One way to store a guest ID photo (W1). Used by staff-guest-details (save, replace_id, add_id); the Messenger and Telegram doors
// can reuse it later with their own RPCs, because upload, link and remove are passed in as functions (no shared client).
//   1. sniffImage (JPEG, PNG, WebP by magic bytes)  2. stripMetadata  3. 4 MB limit
//   4. upload `<companion id>/<uuid>.<ext>` with upsert false (the caller's upload fn must not overwrite)
//   5. link through the caller's RPC  6. when the link fails, remove the uploaded object
// Never logs. Reasons are codes only: bad_image, image_too_large, upload_failed, or the caller's own link code.
import { sniffImage, stripMetadata } from '../guest-intake/validate.ts';

export const ID_PHOTO_MAX_BYTES = 4_000_000;
export type Prepared = { bytes: Uint8Array; ext: 'jpg' | 'png' | 'webp'; mime: string };

/** Steps 1 to 3: the cleaned bytes and their type, or a refusal code. A file that cannot be cleaned is never stored. */
export function prepareIdPhoto(bytes: Uint8Array): Prepared | 'bad_image' | 'image_too_large' {
  if (!bytes?.length) return 'bad_image';
  if (bytes.length > ID_PHOTO_MAX_BYTES) return 'image_too_large';
  const kind = sniffImage(bytes), clean = kind ? stripMetadata(bytes, kind.ext) : null;
  if (!kind || !clean) return 'bad_image';
  return { bytes: clean, ext: kind.ext, mime: kind.mime };
}

export type StoreArgs<T = string | null | undefined> = {
  /** Raw bytes, prepared here. Give `prepared` instead when the caller already ran prepareIdPhoto (to refuse before any write). */
  bytes?: Uint8Array;
  prepared?: Prepared;
  companionId: string;
  idType?: T;
  /** Link the stored object to the companion; returns a failure code, or null when linked. */
  link: (path: string, idType: T | undefined) => Promise<string | null>;
  /** Returns a failure code, or null when stored. Must not overwrite an existing object. */
  upload: (path: string, bytes: Uint8Array, mime: string) => Promise<string | null>;
  remove: (path: string) => Promise<void>;
  uuid: () => string;
};
export type StoreResult = { ok: true; path: string } | { ok: false; reason: string };

export async function storeIdPhoto<T = string | null | undefined>(a: StoreArgs<T>): Promise<StoreResult> {
  const p = a.prepared ?? (a.bytes ? prepareIdPhoto(a.bytes) : 'bad_image');
  if (typeof p === 'string') return { ok: false, reason: p };
  const path = `${a.companionId}/${a.uuid()}.${p.ext}`;
  if (await a.upload(path, p.bytes, p.mime)) return { ok: false, reason: 'upload_failed' };
  const bad = await a.link(path, a.idType);
  if (bad) { await a.remove(path).catch(() => null); return { ok: false, reason: bad }; }
  return { ok: true, path };
}
