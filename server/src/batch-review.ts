import { randomBytes } from "node:crypto";
import { isDeepStrictEqual } from "node:util";
import { validateToolArgs } from "./validate-args.js";

type Args = Record<string, unknown>;

// Keep approvals at the stdio boundary. A broker can serve many independent
// clients, and an election must never transfer an approval between them.
export class BatchReviews {
  private readonly pending = new Map<string, { proposal: Args; request: Args }>();

  preview(text: string, request: Args, writable: boolean) {
    const proposal = JSON.parse(text) as Args;
    if (!Array.isArray(proposal.changes) || typeof proposal.revision !== "string"
      || !Array.isArray(proposal.excluded) || !Array.isArray(proposal.warnings)
      || proposal.pre_edit_snapshot !== true || !proposal.catalog_id) {
      throw new Error("Incomplete batch preview. Update the plug-in and preview again.");
    }
    if (!writable || !proposal.changes.length) return { proposal };
    const proposal_id = randomBytes(16).toString("hex");
    this.pending.set(proposal_id, { proposal, request: structuredClone(request) });
    if (this.pending.size > 8) this.pending.delete(this.pending.keys().next().value!);
    return { proposal_id, proposal };
  }

  consume(args: Args) {
    const invalid = validateToolArgs("approve_batch", args);
    if (invalid) throw new Error(invalid);
    const id = args.proposal_id as string;
    const saved = this.pending.get(id);
    if (!saved || !isDeepStrictEqual(saved.proposal, args.proposal)) {
      throw new Error("Unknown, expired, used or changed proposal. Preview again.");
    }
    // Consume before any await, including progress notifications or dispatch.
    this.pending.delete(id);
    if (args.decision === "cancel") return null;
    return {
      ...args, operation_id: args.operation_id ?? id,
      proposal: { request: saved.request, revision: saved.proposal.revision },
    };
  }
}
