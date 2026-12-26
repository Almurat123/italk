import { Server } from '@modelcontextprotocol/sdk/server/index.js';
import { StreamableHTTPServerTransport } from '@modelcontextprotocol/sdk/server/streamableHttp.js';
import { ListToolsRequestSchema, CallToolRequestSchema } from '@modelcontextprotocol/sdk/types.js';
import { TOOL_SPECS, MacTools } from './tools.mjs';
import { COMPUTER_INSPECT_SPEC, COMPUTER_SCREENSHOT_SPEC, COMPUTER_USE_SPEC } from './computer-use.mjs';
import { BROWSER_USE_SPEC } from './browser-use.mjs';
import { DIRECT_ACTIONS } from './agent/direct.mjs';

// All calls reach here only after the existing paired-device Ed25519 authentication.
// No public listener or unsigned MCP endpoint is created.
export async function handleMCP(req, res, body, { phone, tasks, policy, home, computerUse, browserUse, version,toolEnabled=()=>true }) {
  const server = new Server({ name: 'italk-device', version }, { capabilities: { tools: {} } });
  const readNames = new Set(['list_directory', 'read_file']);
  const target=computerUse?.target(phone.phoneId);
  const specs = [...TOOL_SPECS,...(target&&target.app!=='*'?[COMPUTER_INSPECT_SPEC]:[]),...(computerUse?.supportsGUI?[COMPUTER_USE_SPEC]:[]),...(computerUse?.supportsScreenshot?[COMPUTER_SCREENSHOT_SPEC]:[]),...(browserUse?.available?[BROWSER_USE_SPEC]:[])].filter(t => toolEnabled(t.name) && (readNames.has(t.name) || DIRECT_ACTIONS.has(t.name)));
  server.setRequestHandler(ListToolsRequestSchema, async () => ({
    tools: [
      ...specs.map(t => ({ name: t.name, description: t.description + (DIRECT_ACTIONS.has(t.name) ? ' Returns a durable task ID; approval and completion are separate.' : ''), inputSchema: t.parameters,
        annotations: { readOnlyHint: readNames.has(t.name) } })),
      { name: 'get_task', description: 'Read the actual status and results of a direct task owned by this phone.', inputSchema: { type: 'object', properties: { taskId: { type: 'string' } }, required: ['taskId'] }, annotations: { readOnlyHint: true } }
    ]
  }));
  const result = (value, isError = false) => ({ content: [{ type: 'text', text: JSON.stringify(value) }], structuredContent: value, isError });
  server.setRequestHandler(CallToolRequestSchema, async ({ params }) => {
    const { name, arguments: args = {} } = params;
    try {
      if (name === 'get_task') {
        const task = tasks.get(phone.phoneId, args.taskId);
        if (task.backend !== 'direct') return result({ error: 'not_direct_task' }, true);
        const events = tasks.events(phone.phoneId, task.id, 0);
        return result({ task, result: events.findLast(e => e.type === 'tool_result')?.data ?? null });
      }
      if(!toolEnabled(name))return result({error:'tool_disabled'},true);
      if (DIRECT_ACTIONS.has(name)) {
        const out = tasks.create(phone.phoneId, req.headers['idempotency-key'], { backend: 'direct', prompt: JSON.stringify({ name, arguments: args }), cwd: policy.roots[0] || home, permissionMode: 'ask', title: 'MCP: ' + name });
        return result({ task: out.task, completed: false });
      }
      if (!readNames.has(name) || typeof args.path !== 'string') return result({ error: 'invalid_arguments' }, true);
      const cwd = policy.check(policy.roots[0] || home);
      if (cwd.verdict !== 'root') return result({ error: 'cwd_not_allowed' }, true);
      const tools = new MacTools({ policy, mode: 'readOnly', cwd: cwd.path,toolEnabled });
      const plan = tools.plan(name, args);
      if (plan.access !== 'auto' || plan.risk !== 'read') return result({ error: 'tool_not_allowed' }, true);
      const out = await tools.run(name, { ...args, path: plan.detail.path }, { plan });
      return result({ ok: out.ok, output: out.output, preview: out.preview }, !out.ok);
    } catch (error) { return result({ error: error.code ?? 'tool_failed', message: String(error.message ?? error).slice(0, 300) }, true); }
  });
  const transport = new StreamableHTTPServerTransport({ sessionIdGenerator: undefined, enableJsonResponse: true });
  res.once('close', () => { void server.close(); });
  await server.connect(transport);
  await transport.handleRequest(req, res, body);
}
