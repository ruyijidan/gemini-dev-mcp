import fs from "node:fs";
import path from "node:path";
import { BridgeError, resolveSafe } from "../security/pathGuard.js";

const MAX_IMAGE_BYTES = 10 * 1024 * 1024; // 10 MiB

const EXT_TO_MIME: Record<string, string> = {
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".webp": "image/webp",
  ".gif": "image/gif",
};

function detectMimeByMagic(buf: Buffer): string | null {
  if (buf.length >= 8
    && buf[0] === 0x89 && buf[1] === 0x50 && buf[2] === 0x4e && buf[3] === 0x47
    && buf[4] === 0x0d && buf[5] === 0x0a && buf[6] === 0x1a && buf[7] === 0x0a) {
    return "image/png";
  }
  if (buf.length >= 3 && buf[0] === 0xff && buf[1] === 0xd8 && buf[2] === 0xff) {
    return "image/jpeg";
  }
  if (buf.length >= 12
    && buf.subarray(0, 4).toString("ascii") === "RIFF"
    && buf.subarray(8, 12).toString("ascii") === "WEBP") {
    return "image/webp";
  }
  if (buf.length >= 6) {
    const hdr = buf.subarray(0, 6).toString("ascii");
    if (hdr === "GIF87a" || hdr === "GIF89a") return "image/gif";
  }
  return null;
}

export interface ReadImageInput {
  root?: string;
  relPath?: string;
  absPath?: string;
  allowedAbsDirs?: string[];
}

export interface ReadImageResult {
  path: string;
  mimeType: string;
  bytes: number;
  data: string;
}

function resolveAllowedAbsImage(absPath: string, allowedAbsDirs: string[]): string {
  if (!path.isAbsolute(absPath) || absPath.includes("\0")) {
    throw new BridgeError("INVALID_PATH", "abs_path must be a clean absolute path");
  }
  let realTarget: string;
  try {
    realTarget = fs.realpathSync.native(absPath);
  } catch (e) {
    const code = (e as NodeJS.ErrnoException).code;
    throw new BridgeError(code === "ENOENT" ? "NOT_FOUND" : "IO_ERROR", `image not accessible: ${code ?? "error"}`);
  }
  for (const base of allowedAbsDirs) {
    let realBase: string;
    try {
      realBase = fs.realpathSync.native(base);
    } catch {
      continue;
    }
    const prefix = realBase.endsWith(path.sep) ? realBase : realBase + path.sep;
    if (realTarget.startsWith(prefix)) {
      return realTarget;
    }
  }
  throw new BridgeError("PATH_OUTSIDE_WORKSPACE", "abs_path is outside allowed image directories");
}

export function readImage(input: ReadImageInput): ReadImageResult {
  let targetReal: string;
  let displayPath: string;

  if (input.absPath) {
    const allowed = input.allowedAbsDirs ?? [];
    if (allowed.length === 0) {
      throw new BridgeError("ABS_PATH_DISABLED", "abs_path is disabled; pass project + path instead");
    }
    targetReal = resolveAllowedAbsImage(input.absPath, allowed);
    displayPath = targetReal;
  } else if (input.root && input.relPath) {
    const resolved = resolveSafe(input.root, input.relPath);
    targetReal = resolved.real;
    displayPath = resolved.rel;
  } else {
    throw new BridgeError("INVALID_INPUT", "provide either (project + path) or abs_path");
  }

  const ext = path.extname(targetReal).toLowerCase();
  const expectedMime = EXT_TO_MIME[ext];
  if (!expectedMime) {
    throw new BridgeError("UNSUPPORTED_IMAGE", `unsupported image extension "${ext}"; allowed: .png, .jpg, .jpeg, .webp, .gif`);
  }

  let st: fs.Stats;
  try {
    st = fs.lstatSync(targetReal);
  } catch (e) {
    const code = (e as NodeJS.ErrnoException).code;
    throw new BridgeError(code === "ENOENT" ? "NOT_FOUND" : "IO_ERROR", `cannot stat image: ${code ?? "error"}`);
  }
  if (!st.isFile()) {
    throw new BridgeError("NOT_A_FILE", "target path is not a regular file");
  }
  if (st.size === 0) {
    throw new BridgeError("EMPTY_FILE", "image file is empty");
  }
  if (st.size > MAX_IMAGE_BYTES) {
    throw new BridgeError("FILE_TOO_LARGE", `image exceeds ${MAX_IMAGE_BYTES} bytes (${st.size} bytes); resize or compress first`);
  }

  const buf = fs.readFileSync(targetReal);
  const magicMime = detectMimeByMagic(buf);
  if (!magicMime || magicMime !== expectedMime) {
    throw new BridgeError("INVALID_IMAGE_CONTENT", `file content does not match expected ${expectedMime} header`);
  }

  return {
    path: displayPath,
    mimeType: magicMime,
    bytes: buf.length,
    data: buf.toString("base64"),
  };
}
