import { spawn } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { BridgeError } from "../security/pathGuard.js";
import { StreamRedactor } from "../security/credentialPrivacy.js";

const SAFE_STAGE_NAME = /^[A-Za-z0-9._-]{1,128}$/;
const MAX_OUTPUT_BYTES = 512 * 1024;

export interface EgoBrowserConfig {
  egoBin?: string;
  egoFileBin?: string;
  allowedLocalStageDirs?: string[];
}

export interface EgoBrowserInput {
  action: "skill" | "version" | "nodejs" | "file_list" | "file_get" | "file_put" | "file_rm";
  script?: string;
  remote_name?: string;
  local_path?: string;
  timeout_seconds?: number;
}

function validateStageName(name: string | undefined): string {
  if (!name || !SAFE_STAGE_NAME.test(name) || name === "." || name === "..") {
    throw new BridgeError("INVALID_STAGE_NAME", "remote_name must match [A-Za-z0-9._-]{1,128}");
  }
  return name;
}

function validateLocalStagePath(localPath: string | undefined, mustExist: boolean, allowedDirs: string[]): string {
  if (!localPath || !path.isAbsolute(localPath) || localPath.includes("\0")) {
    throw new BridgeError("INVALID_PATH", "local_path must be an absolute path inside configured stage directories");
  }
  const normalized = path.resolve(localPath);
  const parent = path.dirname(normalized);
  let realParent: string;
  try {
    realParent = fs.realpathSync.native(parent);
  } catch {
    throw new BridgeError("PARENT_NOT_FOUND", `parent directory does not exist: ${parent}`);
  }
  const allowed = allowedDirs.some((dir) => {
    try {
      const realDir = fs.realpathSync.native(dir);
      const prefix = realDir.endsWith(path.sep) ? realDir : realDir + path.sep;
      return realParent === realDir || realParent.startsWith(prefix);
    } catch {
      return false;
    }
  });
  if (!allowed) {
    throw new BridgeError("PATH_OUTSIDE_STAGE", "local_path must reside inside allowed stage directories");
  }
  const full = path.join(realParent, path.basename(normalized));
  if (mustExist) {
    let realTarget: string;
    try {
      realTarget = fs.realpathSync.native(full);
    } catch {
      throw new BridgeError("NOT_FOUND", `local file not found: ${localPath}`);
    }
    const targetAllowed = allowedDirs.some((dir) => {
      try {
        const realDir = fs.realpathSync.native(dir);
        const prefix = realDir.endsWith(path.sep) ? realDir : realDir + path.sep;
        return realTarget.startsWith(prefix);
      } catch {
        return false;
      }
    });
    if (!targetAllowed) {
      throw new BridgeError("PATH_OUTSIDE_STAGE", "symlink target escapes allowed stage directories");
    }
    return realTarget;
  }
  return full;
}

function runBin(bin: string, args: string[], stdinText: string | undefined, timeoutMs: number): Promise<{ exit_code: number; stdout: string; stderr: string; truncated: boolean }> {
  if (!fs.existsSync(bin)) {
    throw new BridgeError("EGO_NOT_INSTALLED", `binary not found: ${bin}`);
  }
  return new Promise((resolve, reject) => {
    const child = spawn(bin, args, {
      shell: false,
      stdio: ["pipe", "pipe", "pipe"],
      env: {
        PATH: process.env.PATH ?? "/usr/local/bin:/usr/bin:/bin",
        HOME: process.env.HOME ?? "",
        USER: process.env.USER ?? "",
        LANG: process.env.LANG ?? "C.UTF-8",
      },
    });

    const outRedactor = new StreamRedactor();
    const errRedactor = new StreamRedactor();
    let stdout = "";
    let stderr = "";
    let totalBytes = 0;
    let truncated = false;
    let timedOut = false;

    const timer = setTimeout(() => {
      timedOut = true;
      child.kill("SIGTERM");
      setTimeout(() => child.kill("SIGKILL"), 2000).unref();
    }, timeoutMs);

    const append = (isErr: boolean, chunk: Buffer) => {
      const text = (isErr ? errRedactor : outRedactor).feed(chunk);
      if (!text) return;
      const bytes = Buffer.byteLength(text, "utf8");
      if (totalBytes + bytes > MAX_OUTPUT_BYTES) {
        truncated = true;
        const remain = Math.max(0, MAX_OUTPUT_BYTES - totalBytes);
        if (remain > 0) {
          const slice = Buffer.from(text, "utf8").subarray(0, remain).toString("utf8");
          if (isErr) stderr += slice; else stdout += slice;
          totalBytes += remain;
        }
        return;
      }
      if (isErr) stderr += text; else stdout += text;
      totalBytes += bytes;
    };

    child.stdout.on("data", (d: Buffer) => append(false, d));
    child.stderr.on("data", (d: Buffer) => append(true, d));
    child.on("error", (err) => {
      clearTimeout(timer);
      reject(new BridgeError("EGO_EXEC_FAILED", err.message));
    });
    child.on("close", (code) => {
      clearTimeout(timer);
      const outTail = outRedactor.end();
      const errTail = errRedactor.end();
      if (outTail && !truncated) stdout += outTail;
      if (errTail && !truncated) stderr += errTail;
      if (timedOut) {
        reject(new BridgeError("EGO_TIMEOUT", `ego-browser timed out after ${Math.round(timeoutMs / 1000)}s`));
        return;
      }
      resolve({ exit_code: code ?? 1, stdout, stderr, truncated });
    });

    if (stdinText !== undefined) {
      child.stdin.write(stdinText);
    }
    child.stdin.end();
  });
}

export async function runEgoBrowser(input: EgoBrowserInput, cfg: EgoBrowserConfig = {}) {
  const egoBin = cfg.egoBin || "/usr/local/bin/ego-browser";
  const egoFileBin = cfg.egoFileBin || "/usr/local/bin/ego-browser-file";
  const stageDirs = cfg.allowedLocalStageDirs && cfg.allowedLocalStageDirs.length > 0
    ? cfg.allowedLocalStageDirs
    : ["/tmp"];
  const timeoutMs = Math.min(Math.max(input.timeout_seconds ?? 60, 1), 180) * 1000;

  switch (input.action) {
    case "skill":
      return runBin(egoBin, ["skill"], undefined, timeoutMs);
    case "version":
      return runBin(egoBin, ["--version"], undefined, timeoutMs);
    case "nodejs": {
      if (!input.script || !input.script.trim()) {
        throw new BridgeError("INVALID_INPUT", "script is required for action=nodejs");
      }
      return runBin(egoBin, ["nodejs"], input.script, timeoutMs);
    }
    case "file_list":
      return runBin(egoFileBin, ["list"], undefined, timeoutMs);
    case "file_rm":
      return runBin(egoFileBin, ["rm", validateStageName(input.remote_name)], undefined, timeoutMs);
    case "file_get": {
      const name = validateStageName(input.remote_name);
      const local = validateLocalStagePath(input.local_path, false, stageDirs);
      return runBin(egoFileBin, ["get", name, local], undefined, timeoutMs);
    }
    case "file_put": {
      const name = validateStageName(input.remote_name);
      const local = validateLocalStagePath(input.local_path, true, stageDirs);
      return runBin(egoFileBin, ["put", local, name], undefined, timeoutMs);
    }
    default:
      throw new BridgeError("INVALID_ACTION", "unsupported ego_browser action");
  }
}
