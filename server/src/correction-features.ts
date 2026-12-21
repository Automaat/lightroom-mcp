export type Point = { x: number; y: number };
export type Segment = { start: Point; end: Point };
export type Frame = { width: number; height: number; luma: Uint8Array };

const score = (n: number) => Math.round(100 * Math.min(1, n)) / 100;

// At each scale require a dark center surrounded on *all* sides by smooth,
// brighter tiles. A summed-area table makes the work independent of spot size.
export function dustSpots({ width, height, luma }: Frame) {
  const stride = width + 1;
  const sum = new Uint32Array(stride * (height + 1));
  for (let y = 0; y < height; y++) {
    let row = 0;
    for (let x = 0; x < width; x++) {
      row += luma[y * width + x];
      sum[(y + 1) * stride + x + 1] = row + sum[y * stride + x + 1];
    }
  }
  type Spot = Point & { radius_px: number; confidence: number };
  const spots: Spot[] = [];
  for (const r of [2, 4, 7, 11]) {
    const d = 2 * r;
    const mean = (i: number) => (sum[i] + sum[i + d * stride + d] - sum[i + d] - sum[i + d * stride]) / (d * d);
    const neighbors = [-stride - 1, -stride, -stride + 1, -1, 1, stride - 1, stride, stride + 1];
    const step = Math.max(1, Math.floor(r / 2));
    for (let y = 3 * r; y <= height - 3 * r; y += step) {
      for (let x = 3 * r; x <= width - 3 * r; x += step) {
        const i = (y - r) * stride + x - r;
        const center = mean(i);
        let low = 255, high = 0;
        for (const offset of neighbors) {
          const value = mean(i + offset * d);
          low = Math.min(low, value);
          high = Math.max(high, value);
          if (low - center < 10 || high - low > 10) break;
        }
        if (low - center < 10 || high - low > 10) continue;
        const contrast = low - center;
        const confidence = score(contrast / (contrast + 20 + 1.5 * (high - low)));
        if (confidence < 0.5) continue;
        const existing = spots.findIndex(s => Math.hypot(s.x - x, s.y - y) <= 2 * Math.max(r, s.radius_px));
        if (existing >= 0 && spots[existing].confidence >= confidence) continue;
        if (existing >= 0) spots.splice(existing, 1);
        spots.push({ x, y, radius_px: r, confidence });
        spots.sort((a, b) => b.confidence - a.confidence);
        if (spots.length > 12) spots.pop();
      }
    }
  }
  return spots.map(s => ({ ...s, x: s.x / width, y: s.y / height }));
}

type Edge = { along: number; across: number; strength: number };
type Line = { segment: Segment; confidence: number; slope: number };

// Transpose the scan for verticals. Keep at most six edges per scan, then
// vote for lines by their center intercept and rise across the whole image.
function lines({ width, height, luma }: Frame, vertical: boolean): Line[] {
  const length = vertical ? height : width, span = vertical ? width : height;
  const stride = vertical ? 1 : width;
  const scans: Edge[][] = [];
  for (let along = 0; along < length; along += Math.ceil(length / 128)) {
    const edges: Edge[] = [];
    for (let across = 2; across < span - 2; across++) {
      const i = vertical ? along * width + across : across * width + along;
      const strength = Math.abs(luma[i + stride] + luma[i + 2 * stride] - luma[i - stride] - luma[i - 2 * stride]);
      if (strength < 50) continue;
      const last = edges.at(-1);
      if (last && last.across + 3 >= across) {
        if (last.strength >= strength) continue;
        edges.pop();
      }
      edges.push({ along, across, strength });
    }
    scans.push(edges.sort((a, b) => b.strength - a.strength).slice(0, 6));
  }
  const peaks: { slope: number; center: number; votes: number }[] = [];
  const votes = new Uint16Array(span);
  for (let rise = -Math.floor(length / 5); rise <= length / 5; rise += 2) {
    votes.fill(0);
    const slope = rise / length;
    for (const edges of scans) {
      for (const e of edges) {
        const middle = Math.round(e.across - slope * (e.along - length / 2));
        for (let j = middle - 1; j <= middle + 1; j++) {
          if (j >= 0 && j < span) votes[j]++;
        }
      }
    }
    for (let j = 0; j < span; j++) {
      if (votes[j] >= scans.length * 0.55) peaks.push({ slope, center: j, votes: votes[j] });
    }
  }
  const result: Line[] = [];
  for (const peak of peaks.sort((a, b) => b.votes - a.votes)) {
    const matches: Edge[] = [];
    for (const edges of scans) {
      const match = edges.find(e => Math.abs(e.across - peak.center - peak.slope * (e.along - length / 2)) <= 2);
      if (match) matches.push(match);
    }
    if (matches.length < scans.length * 0.65) continue;
    const x = matches.reduce((n, e) => n + e.along, 0) / matches.length;
    const y = matches.reduce((n, e) => n + e.across, 0) / matches.length;
    const slope = matches.reduce((n, e) => n + (e.along - x) * (e.across - y), 0)
      / matches.reduce((n, e) => n + (e.along - x) ** 2, 0);
    function point(at: number) {
      const across = Math.max(0, Math.min(1, (y + slope * (at - x) + 0.5) / span));
      const along = (at + 0.5) / length;
      return vertical ? { x: across, y: along } : { x: along, y: across };
    }
    const segment = { start: point(matches[0].along), end: point(matches.at(-1)!.along) };
    const close = (a: Point, b: Point) => Math.abs(vertical ? a.x - b.x : a.y - b.y) < 0.045;
    if (result.some(l => close(l.segment.start, segment.start) && close(l.segment.end, segment.end))) continue;
    result.push({ segment, slope, confidence: score(matches.length / scans.length) });
    if (result.length === 6) break;
  }
  return result;
}

export function alignment(frame: Frame) {
  const [first, ...others] = lines(frame, false);
  const angle = first && Math.atan(first.slope) * 180 / Math.PI;
  const ambiguous = others.some(l => l.confidence >= first.confidence - 0.1 && Math.abs(first.slope - l.slope) > 0.015);
  const horizon = first && !ambiguous && Math.abs(angle) >= 0.25
    ? { edge: first.segment, counterclockwise_degrees: Math.round(angle * 100) / 100, confidence: first.confidence }
    : null;
  const verticals = lines(frame, true);
  for (const a of verticals) {
    for (const b of verticals) {
      if (b.segment.start.x - a.segment.start.x < 0.18 || b.segment.end.x - a.segment.end.x < 0.18) continue;
      if (Math.max(Math.abs(a.slope), Math.abs(b.slope)) < 0.005) continue;
      return { horizon, verticals: [a.segment, b.segment], confidence: Math.min(a.confidence, b.confidence) };
    }
  }
  return { horizon, verticals: [], confidence: 0 };
}
