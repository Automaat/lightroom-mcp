import { describe, expect, it } from '@jest/globals';
import { listToolsHandler } from '../src/list-tools-handler.js';
import { TOOLSET_NAMES, type Toolset } from '../src/toolsets.js';

// Fixed limits approved for every toolset/read-only combination. Raise only after
// reviewing intentional size changes; lower these when tool definitions shrink.
// #618 adds 947 characters for preview and 1,256 for approval, including separators.
// #603 adds 1,586 characters only to writable Develop listings.
// remove_dust adds 642 characters only to writable Develop listings.
const TOOLS_LIST_SIZE_BUDGETS = [
  { toolsets: [], write: 12, readOnly: 12 },
  { toolsets: ['core'], write: 42_037, readOnly: 18_057 },
  { toolsets: ['develop'], write: 41_305, readOnly: 7_875 },
  { toolsets: ['core', 'develop'], write: 82_782, readOnly: 25_586 },
  { toolsets: ['masks'], write: 38_680, readOnly: 4_000 },
  { toolsets: ['core', 'masks'], write: 79_717, readOnly: 20_057 },
  { toolsets: ['develop', 'masks'], write: 78_085, readOnly: 10_675 },
  { toolsets: ['core', 'develop', 'masks'], write: 119_788, readOnly: 27_332 },
] satisfies Array<{ toolsets: Toolset[]; write: number; readOnly: number }>;

const configurations = TOOLS_LIST_SIZE_BUDGETS.flatMap(({ toolsets, write, readOnly }) =>
  [false, true].map(enabled => ({
    name: `${toolsets.join('+') || 'empty'}, readOnly=${enabled}`,
    toolsets: new Set(toolsets),
    readOnly: enabled,
    budget: enabled ? readOnly : write,
  })),
);

const newGroups = ['analysis', 'workflow', 'delivery'] as const;
const combinations = newGroups.reduce<Toolset[][]>(
  (sets, group) => [...sets, ...sets.map(set => [...set, group])], [[]],
);

type ToolList = ReturnType<typeof listToolsHandler>;
type ListedTool = ToolList['tools'][number];

function toolSizes(list: ToolList): Array<{ name: string; size: number }> {
  return list.tools
    .map(tool => ({ name: tool.name, size: JSON.stringify(tool).length }))
    .sort((a, b) => b.size - a.size);
}

function assertToolListSize(list: ToolList, budget: number): void {
  const total = JSON.stringify(list).length;
  if (total > budget) {
    const largest = toolSizes(list).slice(0, 5)
      .map(tool => `${tool.name} (${tool.size})`).join(', ');
    throw new Error(
      `tools/list is ${total} characters; budget is ${budget}. Five largest tools: ${largest}.`,
    );
  }
}

function syntheticTool(name: string, description: string): ListedTool {
  return { name, description, inputSchema: { type: 'object' } };
}

describe('tools/list size', () => {
  it('covers every group combination in both modes within the approved limits', () => {
    const covered = new Set<string>();
    for (const { toolsets, readOnly, budget } of configurations) {
      for (const additions of combinations) {
        const enabled = new Set([...toolsets, ...additions]);
        covered.add(`${[...enabled].sort().join(',')}:${readOnly}`);
        const workflow = enabled.has('workflow') ? (readOnly ? 1_418 : 7_764) : 0;
        const delivery = enabled.has('delivery') ? (readOnly ? 2_002 : 2_772) : 0;
        const analysis = enabled.has('analysis') ? (readOnly ? 5_706 : 7_874) : 0;
        // The opt-in local_focus argument extends only the core burst tool.
        const focus = enabled.has('analysis') && enabled.has('core') ? 673 : 0;
        assertToolListSize(listToolsHandler(enabled, readOnly), budget + workflow + delivery + analysis + focus);
      }
    }
    expect(covered.size).toBe(2 ** TOOLSET_NAMES.length * 2);
  });

  describe.each(configurations)('$name', ({ name, toolsets, readOnly, budget }) => {
    it('prints every tool largest first and guards the serialized total', () => {
      const list = listToolsHandler(toolsets, readOnly);
      console.log([
        name,
        ...toolSizes(list).map(tool => `${tool.name}: ${tool.size} characters`),
        `Total: ${JSON.stringify(list).length} characters (budget: ${budget})`,
      ].join('\n'));

      assertToolListSize(list, budget);
    });

    it('accepts the exact fixed limit and rejects overflow', () => {
      const list = listToolsHandler(toolsets, readOnly);
      const first = list.tools[0];
      const exact = first ? { tools: [
        { ...first, description: `${first.description ?? ''}${'x'.repeat(budget - JSON.stringify(list).length)}` },
        ...list.tools.slice(1),
      ] } : list;

      expect(JSON.stringify(exact).length).toBe(budget);
      expect(() => assertToolListSize(exact, budget)).not.toThrow();
      expect(() => assertToolListSize(exact, budget - 1)).toThrow(`budget is ${budget - 1}`);
      const over = first ? { tools: [
        { ...exact.tools[0], description: `${exact.tools[0].description ?? ''}x` },
        ...exact.tools.slice(1),
      ] } : { tools: [syntheticTool('new', '')] };

      if (first) expect(JSON.stringify(over).length).toBe(budget + 1);
      expect(() => assertToolListSize(over, budget)).toThrow(`budget is ${budget}`);
    });

    it('rejects a 10000-character description increase on any listed tool', () => {
      const list = listToolsHandler(toolsets, readOnly);
      for (const [index, tool] of list.tools.entries()) {
        const enlarged = { tools: list.tools.map((entry, entryIndex) => entryIndex === index
          ? { ...entry, description: `${tool.description ?? ''}${'x'.repeat(10_000)}` }
          : entry) };

        expect(() => assertToolListSize(enlarged, budget)).toThrow(`budget is ${budget}`);
      }
    });
  });

  it('accepts exactly the budget using JSON characters including the list envelope', () => {
    const list = { tools: [syntheticTool('unicode', 'Zażółć 🖼️')] };
    const total = JSON.stringify(list).length;

    expect(() => assertToolListSize(list, total)).not.toThrow();
    expect(() => assertToolListSize(list, total - 1)).toThrow(`budget is ${total - 1}`);
  });

  it('names the total, budget and five largest tools when over budget', () => {
    const list = { tools: [
      syntheticTool('smallest', 'x'),
      syntheticTool('fourth', 'x'.repeat(400)),
      syntheticTool('largest', 'x'.repeat(1000)),
      syntheticTool('fifth', 'x'.repeat(200)),
      syntheticTool('second', 'x'.repeat(800)),
      syntheticTool('third', 'x'.repeat(600)),
    ] };
    const total = JSON.stringify(list).length;
    const largest = ['largest', 'second', 'third', 'fourth', 'fifth'].map(name => {
      const tool = list.tools.find(tool => tool.name === name)!;
      return `${name} (${JSON.stringify(tool).length})`;
    }).join(', ');

    expect(() => assertToolListSize(list, total - 1)).toThrow(
      `tools/list is ${total} characters; budget is ${total - 1}. Five largest tools: ${largest}.`,
    );
  });
});
