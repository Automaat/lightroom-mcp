import { afterEach, beforeEach, describe, expect, it, jest } from "@jest/globals";
import { mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { delimiter, isAbsolute, join, relative } from "node:path";
import { tmpdir } from "node:os";
import { verifyExport } from "../src/verify-export.js";

let dir: string;
let manifest: string;
let photo: string;
const jpeg = {
  SourceFile: "-", "File:FileType": "JPEG", "File:ImageWidth": 300, "File:ImageHeight": 200,
  "IFD1:ImageWidth": 30, "IFD1:ImageHeight": 20,
};
const result = (data: unknown) => ({ status: 0, stdout: JSON.stringify(data), stderr: "" });
const check = () => result([jpeg]);
const row = () => ({
  id: "1", uuid: "secret-id", status: "exported", path: photo,
  bytes: 5, format: "jpeg", width: 300, height: 200,
});

function save(rows: unknown[], expected?: unknown) {
  writeFileSync(manifest, JSON.stringify({ catalog_id: "secret", manifest: rows, expect: expected }));
}

beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), "proof-"));
  manifest = join(dir, "proof.json");
  photo = join(dir, "-© Łódź 🐈 $(echo 1); & [x] ' #.jpg");
  writeFileSync(photo, "proof");
  save([row()]);
});
afterEach(() => rmSync(dir, { recursive: true, force: true }));

describe("verify-export", () => {
  it("does not mistake raw preview sizes for expected or missing measurements", () => {
    const raw = { ...row(), format: "dng", width: undefined, height: undefined, metadata_incomplete: true };
    const read = () => result([{ "File:FileType": "DNG", "IFD0:ImageWidth": 256, "SubIFD:ImageWidth": 6000 }]);
    save([raw]);
    expect(verifyExport(manifest, read).results[0]).toMatchObject({ status: "checked", width: null, height: null });
    save([raw], { width: 6000 });
    expect(verifyExport(manifest, read).results[0]).toMatchObject({ status: "mismatch", mismatches: ["width"] });
  });

  it("matches text returned as JSON numbers or booleans", () => {
    save([row()], { rights: "2026", profile: "false" });
    const read = () => result([{ ...jpeg, "IFD0:Copyright": 2026, "ICC_Profile:ProfileDescription": false }]);
    expect(verifyExport(manifest, read).ok).toBe(true);
  });

  it("ignores empty and relative PATH entries even when they contain an executable", () => {
    const name = process.platform === "win32" ? "exiftool.exe" : "exiftool";
    writeFileSync(join(dir, name), "invalid executable", { mode: 0o700 });
    const previous = process.env.PATH;
    try {
      const local = relative(process.cwd(), dir);
      process.env.PATH = ["", ".", isAbsolute(local) ? "relative" : local].join(delimiter);
      expect(verifyExport(manifest).results[0].status).toBe("exiftool_unavailable");
    } finally {
      process.env.PATH = previous;
    }
  });

  if (process.platform !== "win32") {
    it("refuses symlinks and runs an absolute ExifTool with fixed arguments and the correct stdin", () => {
      const link = join(dir, "alias");
      symlinkSync(photo, link);
      save([{ ...row(), path: link }, row()]);
      writeFileSync(join(dir, "exiftool"), [
        "#!" + process.execPath,
        "const args = process.argv.slice(2);",
        "if (args[0] !== '-config' || args[1] !== '' || args.at(-1) !== '-' || !args.includes('-G1:4')) process.exit(1);",
        "if (args.some(arg => arg.includes('/') || arg.includes('='))) process.exit(2);",
        "if (require('node:fs').readFileSync(0, 'utf8') !== 'proof') process.exit(3);",
        "console.log(" + JSON.stringify(check().stdout) + ");",
      ].join("\n"), { mode: 0o700 });
      const previous = process.env.PATH;
      try {
        process.env.PATH = [join(dir, "missing"), dir].join(delimiter);
        expect(verifyExport(manifest).results.map(r => r.status)).toEqual(["unreadable_file", "checked"]);
      } finally {
        process.env.PATH = previous;
      }
    });
  }

  it("reads the exact unusual filename and compares primary dimensions and grouped tags privately", () => {
    save([row()], { width: 300, height: 200, profile: "Studio ICC", rights: "© Private", gps: false });
    const report = verifyExport(manifest, (fd, timeout) => {
      expect(timeout).toBe(5000);
      expect(readFileSync(fd, "utf8")).toBe("proof");
      return result([{ ...jpeg, "ICC_Profile:ProfileDescription": "Studio ICC",
        "IPTC:CopyrightNotice": "© Private", "XMP-dc:Rights": "© Private" }]);
    });
    expect(report).toEqual({ ok: true, results: [{ row: 1, status: "checked", mismatches: [],
      bytes: 5, width: 300, height: 200, profile: true, rights: true, gps: false }] });
    expect(readFileSync(photo, "utf8")).toBe("proof");
  });

  it("lists all failures, including conflicting copies, without printing values or paths", () => {
    save([{ ...row(), format: "png", bytes: 4, width: 301 }], { height: 201, profile: true, rights: "secret" });
    const report = verifyExport(manifest, () => result([{ ...jpeg,
      "IFD0:Copyright": "secret", "XMP-dc:Copy1:Rights": "someone else", "GPS:GPSLatitude": 51.123,
    }]));
    expect(report.ok).toBe(false);
    expect(report.results[0]).toMatchObject({ status: "mismatch",
      mismatches: ["bytes", "format", "width", "height", "profile", "rights", "gps"] });
    expect(JSON.stringify(report)).not.toMatch(/secret|someone else|51\.123|proof|echo/);
  });

  it.each([["hif", "HEIC"], ["heif", "HEIC"], ["jpe", "JPEG"]])("checks original .%s content types", (format, type) => {
    save([{ ...row(), format }]);
    expect(verifyExport(manifest, () => result([{ ...jpeg, "File:FileType": type }])).ok).toBe(true);
    const wrong = verifyExport(manifest, () => result([{ ...jpeg, "File:FileType": "GIF" }]));
    expect(wrong.results[0]).toMatchObject({ status: "mismatch", mismatches: ["format"] });
  });

  it.each(["PSD", "PSB"])("compares %s dimensions from the Photoshop group", type => {
    const tags = { "File:FileType": type, "Photoshop:ImageWidth": 300, "Photoshop:ImageHeight": 200 };
    save([{ ...row(), format: type.toLowerCase() }], { height: 200 });
    expect(verifyExport(manifest, () => result([tags])).ok).toBe(true);
    const wrong = verifyExport(manifest, () => result([{ ...tags, "Photoshop:ImageWidth": 301 }]));
    expect(wrong.results[0]).toMatchObject({ status: "mismatch", mismatches: ["width"] });
  });

  it.each([["TIFF", "IFD0"], ["PNG", "PNG"]])("uses primary %s measurements when headers were incomplete", (type, group) => {
    save([{ ...row(), format: type.toLowerCase(), width: undefined, height: undefined, metadata_incomplete: true }],
      { profile: false, rights: true, gps: true });
    const report = verifyExport(manifest, () => result([{
      "File:FileType": type, [group + ":ImageWidth"]: 500, [group + ":ImageHeight"]: 400,
      "XMP-iptcExt:LocationShownGPSLatitude": 0, "XMP-dc:Rights-en": "private",
    }]));
    expect(report.ok).toBe(true);
    expect(report.results[0]).toMatchObject({ width: 500, height: 400, gps: true });
  });

  it("skips unproven rows even if given a path, distinguishes missing files, and continues in order", () => {
    const statuses = ["uncertain", "missing", "failed", "skipped", "not_attempted"];
    save([...statuses.map(status => ({ ...row(), status })), { ...row(), path: join(dir, "gone") },
      { ...row(), path: dir }, { ...row(), path: "relative" }, { ...row(), uuid: undefined },
      { ...row(), status: "secret" }, { ...row(), path: join(dir, "x".repeat(4096)) }, row()]);
    const run = jest.fn(check);
    const report = verifyExport(manifest, run);
    expect(report.ok).toBe(false);
    expect(run).toHaveBeenCalledTimes(1);
    expect(report.results.slice(0, 5)).toEqual(statuses.map((reason, i) => ({ row: i + 1, status: "not_checked", reason })));
    expect(report.results.slice(5).map(r => r.status)).toEqual(["missing_file", "unreadable_file",
      "invalid_row", "invalid_row", "invalid_row", "invalid_row", "checked"]);
  });

  it.each([["ENOENT", "exiftool_unavailable"], ["ETIMEDOUT", "timeout"], ["ENOBUFS", "exiftool_error"]])(
    "reports %s and suppresses diagnostics", (code, status) => {
      const error = Object.assign(new Error(photo), { code });
      expect(verifyExport(manifest, () => ({ ...check(), error, stderr: photo })))
        .toEqual({ ok: false, results: [{ row: 1, status }] });
    });

  it.each([{ ...check(), stderr: "private" }, { ...check(), status: 1 }, { ...check(), stdout: "private" },
    result([]), result([jpeg, jpeg]), result([{ ImageWidth: 300 }]), result([{ ...jpeg, "ExifTool:Warning": "private" }]),
    result([{ ...jpeg, GPSLatitude: 30 }])])("fails closed on diagnostic or invalid output %#", output => {
    const report = verifyExport(manifest, () => output);
    expect(report.ok).toBe(false);
    expect(JSON.stringify(report)).not.toContain("private");
  });

  it("does not print untrusted dimension values or validate a thumbnail", () => {
    const report = verifyExport(manifest, () => result([{ ...jpeg, "File:ImageWidth": "private", "File:ImageHeight": 0 }]));
    expect(report.results[0]).toMatchObject({ status: "mismatch", mismatches: ["width", "height"], width: null, height: null });
  });

  it("rejects oversized or malformed manifests and invalid policy before inspection", () => {
    const run = jest.fn(check);
    for (const invalid of [[], [null], Array(101).fill(row())]) {
      save(invalid);
      expect(() => verifyExport(manifest, run)).toThrow();
    }
    for (const expected of [null, { profile: "" }, { width: -1 }, { gps: "false" }, { typo: true }]) {
      save([row()], expected);
      expect(() => verifyExport(manifest, run)).toThrow();
    }
    writeFileSync(manifest, " ".repeat(1024 * 1024 + 1));
    expect(() => verifyExport(manifest, run)).toThrow(/large/);
    expect(run).not.toHaveBeenCalled();
  });
});
