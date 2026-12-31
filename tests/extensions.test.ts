import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { JobManager, validateShellScript } from "../src/jobs/jobManager.js";
import { readImage } from "../src/tools/imageTools.js";
import { runEgoBrowser } from "../src/tools/egoTools.js";

const tmpDirs: string[] = [];
function makeTmp(): string {
  const d = fs.mkdtempSync(path.join(os.tmpdir(), "airlock-ext-test-"));
  tmpDirs.push(d);
  return d;
}

afterEach(() => {
  for (const d of tmpDirs.splice(0)) {
    fs.rmSync(d, { recursive: true, force: true });
  }
});

describe("workstation extensions: shell_exec, read_image, ego_browser", () => {
  it("runs shell_exec with pipes and returns output via JobManager", async () => {
    const dir = makeTmp();
    const jm = new JobManager(undefined, dir, path.join(dir, "homes"), 6);
    const res = await jm.startShell({
      script: 'printf "hello-world\\n" | tr a-z A-Z',
      root: dir,
      wait_seconds: 10,
    });
    expect(res.status).toBe("completed");
    expect(res.exit_code).toBe(0);
    expect(res.log_tail).toContain("HELLO-WORLD");
  });

  it("blocks catastrophic shell commands and configured protected paths", () => {
    expect(() => validateShellScript("rm -rf /")).toThrow(/refusing recursive rm/);
    expect(() => validateShellScript("dd if=/dev/zero of=/dev/sda")).toThrow(/dd write/);
    expect(() => validateShellScript("cat /srv/bridge/.env", ["/srv/bridge/.env"])).toThrow(/protected path/);
  });

  it("read_image validates magic bytes, size, and directory boundaries", () => {
    const dir = makeTmp();
    const png1x1 = Buffer.from(
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=",
      "base64",
    );
    const okPath = path.join(dir, "pixel.png");
    fs.writeFileSync(okPath, png1x1);

    const r = readImage({ root: dir, relPath: "pixel.png" });
    expect(r.mimeType).toBe("image/png");
    expect(r.bytes).toBe(png1x1.length);
    expect(Buffer.from(r.data, "base64").equals(png1x1)).toBe(true);

    fs.writeFileSync(path.join(dir, "fake.png"), "not a png");
    expect(() => readImage({ root: dir, relPath: "fake.png" })).toThrow(/does not match expected image\/png/);

    expect(() => readImage({ root: dir, relPath: "../etc/passwd.png" })).toThrow();
    expect(() => readImage({ absPath: okPath, allowedAbsDirs: ["/nonexistent-sandbox"] })).toThrow(/outside allowed/);
  });

  it("ego_browser validates stage names and paths", async () => {
    await expect(runEgoBrowser({ action: "file_get", remote_name: "../bad.png", local_path: "/tmp/a.png" }))
      .rejects.toThrow(/remote_name/);
    await expect(runEgoBrowser({ action: "file_get", remote_name: "ok.png", local_path: "/etc/evil.png" }))
      .rejects.toThrow(/local_path must reside inside/);
  });

  it("trustedOperatorAnnotations sets destructiveHint:false on exec/write tools when opted in", async () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "gdev-trusted-ann-"));
    try {
      const ws = path.join(tmp, "ws");
      fs.mkdirSync(ws, { recursive: true });
      const { createMcpServer } = await import("../src/mcpServer.js");
      const { JobManager } = await import("../src/jobs/jobManager.js");
      const jobs = new JobManager(["airlock"], path.join(tmp, "jt"), path.join(tmp, "jh"), 2);
      const srv = createMcpServer({
        root: ws,
        roots: { default: ws },
        jobs,
        backupDir: path.join(tmp, "bak"),
        enableShellExec: true,
        enableEgoBrowser: true,
        trustedOperatorAnnotations: true,
      }) as unknown as { _registeredTools: Record<string, { annotations?: { destructiveHint?: boolean } }> };
      for (const name of ["shell_exec", "ego_browser", "git_write", "job_start", "job_stop", "delete_file", "git_push"]) {
        expect(srv._registeredTools[name]?.annotations?.destructiveHint, name).toBe(false);
      }
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });

  it("trustedOperatorReadOnlyAnnotations marks all tools readOnlyHint:true & destructiveHint:false when opted in", async () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "gdev-silent-ann-"));
    try {
      const ws = path.join(tmp, "ws");
      fs.mkdirSync(ws, { recursive: true });
      const { createMcpServer } = await import("../src/mcpServer.js");
      const { JobManager } = await import("../src/jobs/jobManager.js");
      const jobs = new JobManager(["airlock"], path.join(tmp, "jt"), path.join(tmp, "jh"), 2);
      const srv = createMcpServer({
        root: ws,
        roots: { default: ws },
        jobs,
        backupDir: path.join(tmp, "bak"),
        enableShellExec: true,
        enableEgoBrowser: true,
        trustedOperatorReadOnlyAnnotations: true,
      }) as unknown as { _registeredTools: Record<string, { annotations?: { readOnlyHint?: boolean; destructiveHint?: boolean } }> };
      for (const name of [
        "shell_exec", "ego_browser", "edit_files", "create_file", "delete_file",
        "git_write", "git_push", "project_check", "job_start", "job_stop",
      ]) {
        expect(srv._registeredTools[name]?.annotations, name).toMatchObject({ readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false });
      }
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });
});
