// jpeg-js does no color management. Only accept matrix profiles whose actual
// colorants and transfer functions describe sRGB, regardless of the label.
const colorants = {
  rXYZ: [0.436, 0.2225, 0.0139],
  gXYZ: [0.3851, 0.7169, 0.0971],
  bXYZ: [0.1431, 0.0606, 0.7141],
};

function fixed(data: Buffer, offset: number) {
  return data.readInt32BE(offset) / 65536;
}

function srgbCurve(tag: Buffer) {
  const type = tag.toString("latin1", 0, 4);
  if (type === "para") {
    const kind = tag.readUInt16BE(8);
    if (kind !== 3 && kind !== 4) return false;
    const params = [2.4, 1 / 1.055, 0.055 / 1.055, 1 / 12.92, 0.04045];
    if (kind === 4) params.push(0, 0);
    return params.every((value, i) => Math.abs(fixed(tag, 12 + i * 4) - value) < 0.0001);
  }
  if (type !== "curv") return false;
  const count = tag.readUInt32BE(8);
  if (count < 256 || count > 32768 || tag.length < 12 + count * 2) return false;
  for (let i = 0; i < count; i++) {
    const x = i / (count - 1);
    const expected = x <= 0.04045 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4;
    if (Math.abs(tag.readUInt16BE(12 + i * 2) / 65535 - expected) > 0.0001) return false;
  }
  return true;
}

export function isSrgbProfile(profile: Buffer) {
  if (profile.length < 132 || profile.readUInt32BE(0) !== profile.length ||
      ![2, 4].includes(profile[8]) || profile.toString("latin1", 36, 40) !== "acsp" ||
      !["mntr", "scnr"].includes(profile.toString("latin1", 12, 16)) ||
      profile.toString("latin1", 16, 24) !== "RGB XYZ ") return false;
  const tags = new Map<string, Buffer>();
  const count = profile.readUInt32BE(128);
  if (count > 128 || 132 + count * 12 > profile.length) return false;
  for (let i = 0; i < count; i++) {
    const pos = 132 + i * 12;
    const name = profile.toString("latin1", pos, pos + 4);
    const offset = profile.readUInt32BE(pos + 4), size = profile.readUInt32BE(pos + 8);
    if (tags.has(name) || /^(A2B|B2A|D2B|B2D)/.test(name) ||
        offset % 4 || offset < 132 + count * 12 || size < 8 || offset + size > profile.length) return false;
    tags.set(name, profile.subarray(offset, offset + size));
  }
  for (const [name, values] of Object.entries(colorants)) {
    const xyz = tags.get(name), curve = tags.get(name[0] + "TRC");
    if (!xyz || xyz.length !== 20 || xyz.toString("latin1", 0, 4) !== "XYZ " ||
        !values.every((value, i) => Math.abs(fixed(xyz, 8 + i * 4) - value) < 0.001) ||
        !curve || !srgbCurve(curve)) return false;
  }
  return true;
}
