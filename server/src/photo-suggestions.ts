import { randomBytes } from "node:crypto";

export class SuggestionError extends Error {}

interface Identity {
  uuid: string;
  id: number;
  lastEditTime?: number;
  editCount?: number;
}
interface Change extends Identity {
  keyword?: string;
  score?: number;
}

export interface PreviewRequest {
  catalog_id: string;
  uuids: string[];
  species?: string[];
}

export interface Approval {
  catalog_id: string;
  proposal_id: string;
  selections: Change[];
}

function provenance(raw: string) {
  const { publisher, source, revision, license } = JSON.parse(raw) as Record<string, unknown>;
  if (![publisher, source, revision, license].every(v => typeof v === "string" && v.trim() && v.length <= 512)) {
    throw new SuggestionError("Record publisher, source, revision and license in LIGHTROOM_MCP_CLIP.");
  }
  return { publisher, source, revision, license };
}

function cosine(a: number[], b: number[]) {
  if (a.length !== b.length) throw new SuggestionError("CLIP dimension mismatch.");
  return a.reduce((sum, x, i) => sum + x * b[i], 0);
}

function speciesNames(paths: string[]) {
  const leaves = paths.map(path => {
    const parts = path.split("|");
    if (parts.some(p => !p || p.trim() !== p || /\p{Cc}/u.test(p))) {
      throw new SuggestionError("Supply exact non-empty keyword levels.");
    }
    return parts.at(-1)!;
  });
  if (new Set(leaves.map(s => s.toLowerCase())).size !== leaves.length) {
    throw new SuggestionError("Each species needs a distinct leaf name.");
  }

  return leaves;
}

async function classifier(paths: string[], leaves: string[], embed: (text: string) => Promise<number[]>) {
  const good = await embed("a beautifully composed professional photograph");
  const poor = await embed("a poorly composed amateur snapshot");
  const species: number[][] = [];
  for (const leaf of leaves) species.push(await embed("a wildlife photograph of a " + leaf));
  const other: number[][] = [];
  if (paths.length) {
    for (const text of ["a landscape photograph", "a photograph of an object", "a photograph of another animal"]) {
      other.push(await embed(text));
    }
  }

  return (vector: number[], identity: Identity) => {
    const change: Change = { ...identity };
    const contrast = cosine(vector, good) - cosine(vector, poor);
    const aesthetic = { contrast, confidence_margin: Math.abs(contrast) };
    if (Math.abs(contrast) >= 0.005) {
      change.score = Math.round(Math.max(0, Math.min(100, 50 + 500 * contrast)));
    }
    if (!paths.length) return { change, aesthetic };

    const ranked = species.map((v, i) => ({ keyword: paths[i], similarity: cosine(vector, v) }))
      .sort((a, b) => b.similarity - a.similarity);
    const background = Math.max(...other.map(v => cosine(vector, v)));
    const { keyword, similarity } = ranked[0];
    const margin = similarity - Math.max(background, ranked[1]?.similarity ?? -1);
    const status = similarity < 0.2 || similarity <= background ? "out_of_scope"
      : margin < 0.02 ? "uncertain" : "suggested";
    if (status === "suggested") change.keyword = keyword;
    return { change, aesthetic, species: { status, similarity, confidence_margin: margin } };
  };
}

type Saved = { catalog: string; version: string; changes: Change[] };

// Approvals belong to one stdio client, even when several share a broker.
export class PhotoSuggestions {
  private readonly pending = new Map<string, Saved>();

  async preview(request: PreviewRequest, raw: string, version: string, writable: boolean,
    embed: (text: string) => Promise<number[]>,
    resolve: () => Promise<(Identity & { missing?: boolean })[]>,
    current: (photo: Identity) => Promise<number[] | string>, signal: AbortSignal) {
    const model = provenance(raw);
    const paths = request.species ?? [];
    const leaves = speciesNames(paths);
    signal.throwIfAborted();
    const photos = await resolve();
    const classify = await classifier(paths, leaves, async text => {
      signal.throwIfAborted();
      return embed(text);
    });
    signal.throwIfAborted();
    const results = [];
    const skipped = [];
    for (const photo of photos) {
      signal.throwIfAborted();
      const { id, uuid, lastEditTime, editCount } = photo;
      const vector = photo.missing ? "missing_photo" : await current(photo);
      if (typeof vector === "string") skipped.push({ uuid, status: vector });
      else results.push(classify(vector, { id, uuid, lastEditTime, editCount }));
    }
    signal.throwIfAborted();
    results.sort((a, b) => b.aesthetic.contrast - a.aesthetic.contrast || a.change.id - b.change.id);
    const changes = results.map(row => row.change).filter(c => c.score !== undefined || c.keyword !== undefined);
    let proposal_id;
    if (writable && changes.length) {
      proposal_id = randomBytes(16).toString("hex");
      this.pending.set(proposal_id, { catalog: request.catalog_id, version, changes });
      if (this.pending.size > 8) this.pending.delete(this.pending.keys().next().value!);
    }
    return { model, method: "clip-prompt-contrast-v1", proposal_id, results, skipped };
  }

  consume({ catalog_id, proposal_id, selections }: Approval, version: string) {
    const saved = this.pending.get(proposal_id);
    if (!saved || saved.catalog !== catalog_id || saved.version !== version) {
      throw new SuggestionError("Unknown, expired or changed proposal. Preview again.");
    }
    const seen = new Set<string>();
    for (const selection of selections) {
      const { uuid, id, lastEditTime, editCount, score, keyword } = selection;
      const row = saved.changes.find(c => c.uuid === uuid);
      if (!row || seen.has(uuid) || row.id !== id || row.lastEditTime !== lastEditTime ||
        row.editCount !== editCount || (score !== undefined && score !== row.score) ||
        (keyword !== undefined && keyword !== row.keyword)) {
        throw new SuggestionError("Echo only selected changes from the preview.");
      }
      seen.add(uuid);
    }
    this.pending.delete(proposal_id);
  }
}
