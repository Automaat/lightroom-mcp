// Camera tilt from near-vertical edges. Perspective makes verticals converge,
// so lean is fitted as tilt + perspective * distance from the image center.
import type { Frame } from "./correction-features.js";

type Lean = { x: number; slope: number; length: number };
type Edge = { x: number; sign: number; used?: boolean };
type Track = { xs: number[]; ys: number[]; x: number; slope: number; sign: number; missed: number };
const MAX_SLOPE = 0.2;
const MIN_LENGTH = 0.12;
const MIN_TOTAL_LENGTH = 0.6;
const MIN_AGREEMENT = 0.35;
const TOLERANCE = Math.tan(0.5 * Math.PI / 180);

const mean = (values: number[]) => values.reduce((a, b) => a + b, 0) / values.length;

function rowEdges({ width, luma }: Frame, y: number): Edge[] {
  const row = y * width, edges: Edge[] = [];
  const gradient = (x: number) => luma[row + x + 1] + luma[row + x + 2] - luma[row + x - 1] - luma[row + x - 2];
  for (let x = 3; x < width - 3; x++) {
    const g = gradient(x), strength = Math.abs(g);
    if (strength < 36) continue;
    const before = Math.abs(gradient(x - 1)), after = Math.abs(gradient(x + 1));
    if (strength < before || strength <= after) continue;
    const bend = before - 2 * strength + after;
    edges.push({ x: x + (bend < 0 ? 0.5 * (before - after) / bend : 0), sign: Math.sign(g) });
  }
  return edges;
}

// Follows each strong vertical edge down the image, row by row.
function verticalEdges(frame: Frame): Lean[] {
  const { width, height } = frame;
  let open: Track[] = [];
  const tracks: Track[] = [];
  for (let y = 0; y < height; y++) {
    const edges = rowEdges(frame, y);
    for (const track of open) {
      const expected = track.x + track.slope * (track.missed + 1);
      let best: Edge | undefined;
      for (const edge of edges) {
        const gap = Math.abs(edge.x - expected);
        if (edge.used || edge.sign !== track.sign || gap > 1.2) continue;
        if (!best || gap < Math.abs(best.x - expected)) best = edge;
      }
      if (!best) { track.missed++; continue; }
      best.used = true;
      track.xs.push(best.x);
      track.ys.push(y);
      const back = Math.max(0, track.xs.length - 24);
      if (track.xs.length > 8) track.slope = (best.x - track.xs[back]) / (y - track.ys[back]);
      track.x = best.x;
      track.missed = 0;
    }
    tracks.push(...open.filter(t => t.missed > 3));
    open = open.filter(t => t.missed <= 3);
    for (const { x, sign, used } of edges) {
      if (!used) open.push({ xs: [x], ys: [y], x, slope: 0, sign, missed: 0 });
    }
  }
  const leans: Lean[] = [];
  for (const { xs, ys } of [...tracks, ...open]) {
    const length = ys[ys.length - 1] - ys[0];
    // Chance alignments in texture leave gaps.
    if (length < height * MIN_LENGTH || xs.length < 0.75 * length) continue;
    const my = mean(ys), mx = mean(xs);
    let syy = 0, sxy = 0;
    ys.forEach((y, i) => { syy += (y - my) ** 2; sxy += (y - my) * (xs[i] - mx); });
    const slope = sxy / syy;
    const error = Math.sqrt(mean(xs.map((x, i) => (x - mx - slope * (ys[i] - my)) ** 2)));
    // Branches and folds bend; building edges do not.
    if (error > 0.6 || Math.abs(slope) > MAX_SLOPE) continue;
    leans.push({ x: (mx - width / 2) / width, slope, length: length / height });
  }
  return leans;
}

export function measureTilt(frame: Frame) {
  const leans = verticalEdges(frame);
  const total = leans.reduce((sum, l) => sum + l.length, 0);
  const unclear = { degrees: null, lines: leans.length };
  if (leans.length < 3 || total < MIN_TOTAL_LENGTH) return unclear;
  const agrees = (l: Lean, a: number, b: number) => Math.abs(l.slope - a - b * l.x) < TOLERANCE;
  let best = { a: 0, b: 0, score: -Infinity };
  function consider(a: number, b: number) {
    if (Math.abs(b) > 0.35) return;
    const support = leans.reduce((sum, l) => sum + (agrees(l, a, b) ? l.length : 0), 0);
    // Between equal fits prefer less perspective and less tilt.
    const score = support - 0.5 * Math.abs(b) - Math.abs(a);
    if (score > best.score) best = { a, b, score };
  }
  const longest = [...leans].sort((p, q) => q.length - p.length).slice(0, 60);
  for (const p of longest) {
    consider(p.slope, 0);
    for (const q of longest) {
      if (q.x - p.x < 0.15) continue;
      const b = (q.slope - p.slope) / (q.x - p.x);
      consider(p.slope - b * p.x, b);
    }
  }
  const fit = leans.filter(l => agrees(l, best.a, best.b));
  const weight = fit.reduce((sum, l) => sum + l.length, 0);
  if (fit.length < 3 || weight < MIN_TOTAL_LENGTH || weight < MIN_AGREEMENT * total) return unclear;
  const a = best.a + fit.reduce((sum, l) => sum + l.length * (l.slope - best.a - best.b * l.x), 0) / weight;
  return {
    // Positive: verticals lean right at the top, which a positive CropAngle corrects.
    degrees: Math.round(-Math.atan(a) * 18000 / Math.PI) / 100 + 0,
    lines: fit.length, agreement: Math.round(100 * weight / total) / 100,
  };
}
