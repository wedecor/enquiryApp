/**
 * Enquiry reference images. New uploads store the Storage path
 * (`enquiries/{id}/images/{file}`) in `imagePaths`; older docs hold permanent
 * download URLs in `images`. Mirrors lib/features/enquiries/domain/enquiry_images.dart
 * and scripts/migrations/2026_12_image_urls_to_paths.ts.
 */

export const MAX_IMAGE_PATHS = 30;
export const MAX_IMAGE_PATH_LENGTH = 300;

/** `enquiries/{id}/images/{file}` (one file segment, no extra slashes). */
export function enquiryImagePath(enquiryId: string, fileName: string): string {
  return `enquiries/${enquiryId}/images/${fileName}`;
}

/** Parts of a valid enquiry image path, or null. */
export function parseEnquiryImagePath(path: string): { enquiryId: string; fileName: string } | null {
  if (path.length === 0 || path.length > MAX_IMAGE_PATH_LENGTH) return null;
  const parts = path.split("/");
  if (parts.length !== 4 || parts[0] !== "enquiries" || parts[2] !== "images") return null;
  if (!parts[1] || !parts[3]) return null;
  return { enquiryId: parts[1], fileName: parts[3] };
}

/**
 * Bucket and object path of a Firebase Storage download URL
 * (`…/v0/b/{bucket}/o/{url-encoded path}?alt=media&token=…`), or null.
 */
export function parseDownloadUrl(url: string): { bucket: string; path: string } | null {
  const match = /\/v0\/b\/([^/]+)\/o\/([^?#]+)/.exec(url);
  if (!match) return null;
  try {
    const path = decodeURIComponent(match[2]);
    return path ? { bucket: decodeURIComponent(match[1]), path } : null;
  } catch {
    return null;
  }
}

export function storagePathFromDownloadUrl(url: string): string | null {
  return parseDownloadUrl(url)?.path ?? null;
}

function strings(raw: unknown): string[] {
  return Array.isArray(raw) ? raw.map((e) => (typeof e === "string" ? e.trim() : "")).filter(Boolean) : [];
}

/** `imagePaths` of an enquiry doc. */
export function imagePathsOf(data: Record<string, unknown> | undefined): string[] {
  return strings(data?.imagePaths);
}

/** Legacy `images` URLs of an enquiry doc. */
export function imageUrlsOf(data: Record<string, unknown> | undefined): string[] {
  return strings(data?.images);
}

/**
 * Every image of an enquiry as Storage paths where known: `imagePaths`, then the
 * paths behind legacy URLs not already listed. `urlsWithoutPath` are legacy URLs
 * that don't point at Firebase Storage (kept as URLs).
 */
export function enquiryImageSources(data: Record<string, unknown> | undefined): {
  paths: string[];
  urlsWithoutPath: string[];
} {
  const paths = [...new Set(imagePathsOf(data))];
  const urlsWithoutPath: string[] = [];
  for (const url of imageUrlsOf(data)) {
    const path = storagePathFromDownloadUrl(url);
    if (path === null) {
      if (!urlsWithoutPath.includes(url)) urlsWithoutPath.push(url);
    } else if (!paths.includes(path)) {
      paths.push(path);
    }
  }
  return { paths, urlsWithoutPath };
}
